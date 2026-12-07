-- =====================================================================
-- PERCOM — Fiche v2, LOT B : les écarts lisent les montants SAISIS (manquant / surplus)
-- Projet Supabase cible : PERCOM kuussvvtjjajvasfksnj UNIQUEMENT. Prérequis : LOT A (202612070001).
--
-- MODE RÉTRO-COMPATIBLE :
--   * Signatures et clés JSON de toutes les RPC INCHANGÉES (aucun impact frontend).
--   * Sur les données existantes, les chiffres sont IDENTIQUES : les montants stockés valent
--     l'ancien calcul SMART − caisse (LOT A), et le régularisé historique est attribué au seul
--     type d'écart que chaque fiche pouvait avoir.
--   * Restant calculé PAR TYPE : manquant restant = manquant − régularisé manquant ;
--     surplus restant = surplus − régularisé surplus. montant_regularise reste le TOTAL.
--   * enregistrer_regularisation garde sa signature (type déduit) et délègue à
--     enregistrer_regularisation_par_type (type explicite si la fiche porte les deux écarts).
--   * rapport_objectifs_consolide n'est pas modifiée (non utilisée par le frontend).
-- =====================================================================

-- 0) Préflight.
do $preflight$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema='public' and table_name='fiches_journalieres' and column_name='montant_manquant')
     or to_regprocedure('public.enregistrer_regularisation(uuid,numeric,text,text,text,text,text)') is null then
    raise exception 'PREREQUIS : appliquer le LOT A (202612070001) sur le projet PERCOM kuussvvtjjajvasfksnj.';
  end if;
end;
$preflight$;

-- 1) Régularisé par type + rétro-remplissage (idempotent).
alter table public.fiches_journalieres
  add column if not exists montant_regularise_manquant numeric not null default 0,
  add column if not exists montant_regularise_surplus numeric not null default 0;

comment on column public.fiches_journalieres.montant_regularise_manquant is
  'Cumul des régularisations de type manquant (fiche v2). montant_regularise = total des deux types.';
comment on column public.fiches_journalieres.montant_regularise_surplus is
  'Cumul des régularisations de type surplus (fiche v2). montant_regularise = total des deux types.';

update public.fiches_journalieres f set
  montant_regularise_manquant = case when coalesce(f.montant_surplus, 0) > 0 and coalesce(f.montant_manquant, 0) = 0
                                     then 0 else coalesce(f.montant_regularise, 0) end,
  montant_regularise_surplus  = case when coalesce(f.montant_surplus, 0) > 0 and coalesce(f.montant_manquant, 0) = 0
                                     then coalesce(f.montant_regularise, 0) else 0 end
where f.montant_regularise_manquant + f.montant_regularise_surplus <> coalesce(f.montant_regularise, 0);

alter table public.fiches_journalieres drop constraint if exists fiches_v2_regularise_positif;
alter table public.fiches_journalieres add constraint fiches_v2_regularise_positif
  check (montant_regularise_manquant >= 0 and montant_regularise_surplus >= 0);

-- 2) Calcul central de l'écart d'une fiche (repli sur SMART − caisse si un montant saisi manque).
create or replace function public._fiche_manquant(f public.fiches_journalieres)
returns numeric language sql immutable as $function$
  select coalesce(f.montant_manquant,
    greatest(coalesce(f.montant_smart, f.montant_mobilise, 0) - coalesce(f.montant_caisse, f.montant_rapporte, 0), 0));
$function$;

create or replace function public._fiche_surplus(f public.fiches_journalieres)
returns numeric language sql immutable as $function$
  select coalesce(f.montant_surplus,
    greatest(coalesce(f.montant_caisse, f.montant_rapporte, 0) - coalesce(f.montant_smart, f.montant_mobilise, 0), 0));
$function$;

create or replace function public._fiche_manquant_restant(f public.fiches_journalieres)
returns numeric language sql immutable as $function$
  select greatest(public._fiche_manquant(f) - coalesce(f.montant_regularise_manquant, 0), 0);
$function$;

create or replace function public._fiche_surplus_restant(f public.fiches_journalieres)
returns numeric language sql immutable as $function$
  select greatest(public._fiche_surplus(f) - coalesce(f.montant_regularise_surplus, 0), 0);
$function$;

revoke execute on function public._fiche_manquant(public.fiches_journalieres) from public, anon, authenticated;
revoke execute on function public._fiche_surplus(public.fiches_journalieres) from public, anon, authenticated;
revoke execute on function public._fiche_manquant_restant(public.fiches_journalieres) from public, anon, authenticated;
revoke execute on function public._fiche_surplus_restant(public.fiches_journalieres) from public, anon, authenticated;

-- =====================================================================
-- 3) RÉGULARISATION
-- =====================================================================

create or replace function public.enregistrer_regularisation_par_type(
  p_fiche_id uuid,
  p_montant numeric,
  p_commentaire text,
  p_piece_url text default null,
  p_piece_nom text default null,
  p_numero_compte text default null,
  p_nom_client text default null,
  p_type text default null
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_fiche public.fiches_journalieres; v_moi uuid; v_type text;
  v_manquant numeric; v_surplus numeric; v_rest_m numeric; v_rest_s numeric;
  v_restant numeric; v_reste_apres numeric; v_reg_m numeric; v_reg_s numeric; v_solde boolean;
begin
  if not public.peut_regulariser(p_fiche_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Vous n''avez pas le droit de régulariser cette fiche.');
  end if;

  select id into v_moi from public.agents where user_id = auth.uid() limit 1;
  if v_moi is null then
    return jsonb_build_object('ok', false, 'erreur', 'Agent introuvable.');
  end if;

  -- VERROU : sérialise les règlements concurrents avant lecture du cumul
  select * into v_fiche from public.fiches_journalieres where id = p_fiche_id for update;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Fiche introuvable.');
  end if;

  v_manquant := public._fiche_manquant(v_fiche);
  v_surplus  := public._fiche_surplus(v_fiche);
  v_rest_m   := public._fiche_manquant_restant(v_fiche);
  v_rest_s   := public._fiche_surplus_restant(v_fiche);

  if v_manquant = 0 and v_surplus = 0 then
    return jsonb_build_object('ok', false, 'erreur', 'Cette fiche ne présente aucun écart.');
  end if;
  if v_rest_m <= 0 and v_rest_s <= 0 then
    return jsonb_build_object('ok', false, 'erreur', 'Cet écart est déjà entièrement régularisé.');
  end if;
  if p_type is not null and p_type not in ('manquant', 'surplus') then
    return jsonb_build_object('ok', false, 'erreur', 'Type d''écart invalide (manquant ou surplus).');
  end if;

  v_type := coalesce(p_type, case when v_rest_m > 0 and v_rest_s <= 0 then 'manquant'
                                  when v_rest_s > 0 and v_rest_m <= 0 then 'surplus' end);
  if v_type is null then
    return jsonb_build_object('ok', false, 'erreur',
      'Cette fiche porte un manquant et un surplus : précisez le type d''écart à régulariser.');
  end if;

  v_restant := case when v_type = 'manquant' then v_rest_m else v_rest_s end;
  if v_restant <= 0 then
    return jsonb_build_object('ok', false, 'erreur', format('Aucun %s restant à régulariser sur cette fiche.', v_type));
  end if;
  if p_montant is null or p_montant <= 0 then
    return jsonb_build_object('ok', false, 'erreur', 'Le montant doit être supérieur à zéro.');
  end if;
  if p_montant > v_restant then
    return jsonb_build_object('ok', false,
      'erreur', format('Le montant saisi (%s F) dépasse le restant à régulariser (%s F).', p_montant, v_restant));
  end if;
  if coalesce(trim(p_commentaire), '') = '' then
    return jsonb_build_object('ok', false, 'erreur', 'Le commentaire est obligatoire.');
  end if;
  if v_type = 'surplus' then
    if coalesce(trim(p_numero_compte), '') = '' then
      return jsonb_build_object('ok', false, 'erreur', 'Le numéro de compte du client est obligatoire.');
    end if;
    if coalesce(trim(p_nom_client), '') = '' then
      return jsonb_build_object('ok', false, 'erreur', 'Le nom du client est obligatoire.');
    end if;
  end if;

  insert into public.regularisations (
    fiche_id, agent_id, type_ecart, montant, commentaire,
    piece_jointe_url, piece_jointe_nom, numero_compte, nom_client, regularise_par
  ) values (
    p_fiche_id, v_fiche.agent_id, v_type, p_montant, trim(p_commentaire),
    p_piece_url, p_piece_nom,
    case when v_type = 'surplus' then trim(p_numero_compte) else null end,
    case when v_type = 'surplus' then trim(p_nom_client) else null end,
    v_moi
  );

  v_reg_m := v_fiche.montant_regularise_manquant + case when v_type = 'manquant' then p_montant else 0 end;
  v_reg_s := v_fiche.montant_regularise_surplus  + case when v_type = 'surplus'  then p_montant else 0 end;
  v_reste_apres := v_restant - p_montant;
  v_solde := greatest(v_manquant - v_reg_m, 0) = 0 and greatest(v_surplus - v_reg_s, 0) = 0;

  update public.fiches_journalieres set
    montant_regularise = coalesce(montant_regularise, 0) + p_montant,
    montant_regularise_manquant = v_reg_m,
    montant_regularise_surplus = v_reg_s,
    manquant_regle = v_solde,
    manquant_regle_at = case when v_solde then now() else manquant_regle_at end,
    manquant_regle_par = case when v_solde then v_moi else manquant_regle_par end
  where id = p_fiche_id;

  insert into public.notifications (agent_id, type, titre, message)
  values (
    v_fiche.agent_id, 'validation',
    case when v_reste_apres <= 0 then (case when v_type = 'manquant' then '✅ Manquant soldé' else '✅ Surplus régularisé' end)
         else '💰 Régularisation partielle' end,
    format('%s de %s F enregistrée sur votre fiche du %s.%s',
      case when v_type = 'manquant' then 'Régularisation' else 'Reversement' end,
      p_montant, to_char(v_fiche.date, 'DD/MM/YYYY'),
      case when v_reste_apres <= 0 then ' L''écart est désormais soldé.'
           else format(' Restant : %s F.', v_reste_apres) end)
  );

  return jsonb_build_object('ok', true, 'type', v_type, 'montant', p_montant,
    'cumul', coalesce(v_fiche.montant_regularise, 0) + p_montant,
    'restant', v_reste_apres, 'solde', v_solde,
    'restant_manquant', greatest(v_manquant - v_reg_m, 0),
    'restant_surplus', greatest(v_surplus - v_reg_s, 0));
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

revoke execute on function public.enregistrer_regularisation_par_type(uuid, numeric, text, text, text, text, text, text) from public, anon;
grant execute on function public.enregistrer_regularisation_par_type(uuid, numeric, text, text, text, text, text, text) to authenticated;

-- Signature historique conservée (frontend actuel) : type déduit automatiquement.
CREATE OR REPLACE FUNCTION public.enregistrer_regularisation(p_fiche_id uuid, p_montant numeric, p_commentaire text, p_piece_url text DEFAULT NULL::text, p_piece_nom text DEFAULT NULL::text, p_numero_compte text DEFAULT NULL::text, p_nom_client text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  return public.enregistrer_regularisation_par_type(
    p_fiche_id, p_montant, p_commentaire, p_piece_url, p_piece_nom, p_numero_compte, p_nom_client, null);
end;
$function$;

CREATE OR REPLACE FUNCTION public.solder_ecart(p_fiche_id uuid, p_commentaire text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_fiche public.fiches_journalieres;
  v_rest_m numeric;
  v_rest_s numeric;
  v_commentaire text;
begin
  -- Droits : même règle que la régularisation
  if not public.peut_regulariser(p_fiche_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Vous n''avez pas le droit de régulariser cette fiche.');
  end if;

  select * into v_fiche from public.fiches_journalieres where id = p_fiche_id;
  if not found then
    return jsonb_build_object('ok', false, 'erreur', 'Fiche introuvable.');
  end if;

  if public._fiche_manquant(v_fiche) = 0 and public._fiche_surplus(v_fiche) = 0 then
    return jsonb_build_object('ok', false, 'erreur', 'Cette fiche ne présente aucun écart.');
  end if;

  v_rest_m := public._fiche_manquant_restant(v_fiche);
  v_rest_s := public._fiche_surplus_restant(v_fiche);

  -- Le solde « en un clic » ne concerne que le manquant ; un surplus exige n° compte + nom client.
  if v_rest_m <= 0 then
    if v_rest_s > 0 then
      return jsonb_build_object(
        'ok', false,
        'erreur', 'Un surplus doit être régularisé via le formulaire complet (numéro de compte et nom du client requis).'
      );
    end if;
    return jsonb_build_object('ok', false, 'erreur', 'Cet écart est déjà entièrement régularisé.');
  end if;

  v_commentaire := coalesce(nullif(trim(p_commentaire), ''), 'Soldé par l''administration');

  -- Délègue TOUT à la RPC de régularisation : insertion historique, cumul, solde, notification
  return public.enregistrer_regularisation_par_type(
    p_fiche_id    => p_fiche_id,
    p_montant     => v_rest_m,
    p_commentaire => v_commentaire,
    p_type        => 'manquant'
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_annuler_fiche(p_fiche_id uuid, p_motif text, p_contrepasser_regularisations boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    montant_regularise_manquant = 0,
    montant_regularise_surplus = 0,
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

-- =====================================================================
-- 4) AGRÉGATS
-- =====================================================================

CREATE OR REPLACE FUNCTION public.agent_agregats(p_agent_id uuid, p_date_debut date, p_date_fin date, p_statuts text[] DEFAULT ARRAY['validee'::text])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if not public._peut_lire_agent(p_agent_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  with f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant
    from public.fiches_journalieres fj
    where fj.agent_id = p_agent_id and fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  ),
  react as (select r.reactif, r.montant_cotise from public.reactivations r join f on f.id=r.fiche_id),
  augm  as (select a.ancienne_mise, a.nouvelle_mise from public.augmentations_mise a join f on f.id=a.fiche_id),
  assur as (select s.nb, s.montant from public.assurances_details s join f on f.id=s.fiche_id)
  select jsonb_build_object(
    'ok', true,
    'nb_fiches', (select count(*) from f),
    'total_smart',      (select coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) from f),
    'total_caisse',     (select coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) from f),
    'total_commission', (select coalesce(sum(commission_jour),0) from f),
    'total_manquant',   (select coalesce(sum(e_manquant),0) from f),
    'total_surplus',    (select coalesce(sum(e_surplus),0) from f),
    'total_regularise', (select coalesce(sum(montant_regularise),0) from f),
    -- Restant MANQUANT borné à 0 PAR FICHE (cohérent avec le détail)
    'total_restant',    (select coalesce(sum(e_manquant_restant),0) from f),
    -- Restant SURPLUS borné à 0 PAR FICHE
    'total_surplus_restant', (select coalesce(sum(e_surplus_restant),0) from f),
    'total_comptes_dat',      (select coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0) from f),
    'total_comptes_actives',  (select coalesce(sum(comptes_actives),0) from f),
    'total_clients_parcourus',(select coalesce(sum(nb_clients_parcourus),0) from f),
    'total_adhesions',  (select coalesce(sum(nb_adhesions),0) from f),
    'total_lyde_cash',  (select coalesce(sum(nb_abonnements_lyde_cash),0) from f),
    'total_depot_pe',   (select coalesce(sum(montant_depot_pe),0) from f),
    'total_depot_dat',  (select coalesce(sum(montant_depot_dat),0) from f),
    'total_depot_dav',  (select coalesce(sum(montant_depot_dav),0) from f),
    'reactivations_dossiers',   (select count(*) from react),
    'reactivations_effectives', (select count(*) from react where reactif is true),
    'reactivations_montant',    (select coalesce(sum(montant_cotise),0) from react where reactif is true),
    'augmentations_nb',     (select count(*) from augm),
    'augmentations_hausse', (select coalesce(sum(greatest(coalesce(nouvelle_mise,0)-coalesce(ancienne_mise,0),0)),0) from augm),
    'assurances_nb',      (select coalesce(sum(nb),0) from assur),
    'assurances_montant', (select coalesce(sum(montant),0) from assur),
    'conformite_sans_ecart_initial', (select count(*) from f where e_manquant = 0 and e_surplus = 0),
    'conformite_ecart_solde',        (select count(*) from f where (e_manquant > 0 or e_surplus > 0)
                                       and e_manquant_restant = 0 and e_surplus_restant = 0),
    'par_statut', (select coalesce(jsonb_object_agg(statut_validation, n),'{}'::jsonb) from (
        select coalesce(statut_validation,'en_attente') as statut_validation, count(*) n
        from public.fiches_journalieres
        where agent_id = p_agent_id and date between p_date_debut and p_date_fin
        group by 1) s)
  ) into r;
  return r;
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.equipe_agregats(p_equipe_id uuid DEFAULT NULL::uuid, p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text], p_inclure_chef boolean DEFAULT true, p_membre_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_equipe uuid; v_totaux jsonb; v_par_membre jsonb;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  v_equipe := coalesce(p_equipe_id, public._mon_equipe_de_chef());
  if v_equipe is null then
    return jsonb_build_object('ok', false, 'erreur', 'Aucune équipe déterminée.');
  end if;
  if public._peut_lire_equipe(v_equipe) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  with membres as (
    -- Périmètre = RATTACHEMENT à l'équipe, TOUS statuts (contributions conservées)
    select a.id, a.nom, a.prenom, a.role,
           (a.actif is true and coalesce(a.statut,'')='actif') as est_actif
    from public.agents a
    where a.equipe_id = v_equipe
      and a.role in ('agent','chef')
      and (p_inclure_chef or a.role <> 'chef')
      and (p_membre_id is null or a.id = p_membre_id)
  ),
  f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant
    from public.fiches_journalieres fj
    join membres m on m.id = fj.agent_id
    where fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  )
  select
    jsonb_build_object(
      'nb_membres', (select count(*) from membres),
      'nb_membres_actifs', (select count(*) from membres where est_actif),
      'nb_fiches', (select count(*) from f),
      'total_smart',    (select coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) from f),
      'total_caisse',   (select coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) from f),
      'total_commission',(select coalesce(sum(commission_jour),0) from f),
      'total_manquant', (select coalesce(sum(e_manquant),0) from f),
      'total_surplus',  (select coalesce(sum(e_surplus),0) from f),
      'total_regularise',(select coalesce(sum(montant_regularise),0) from f),
      'total_restant',  (select coalesce(sum(e_manquant_restant),0) from f),
      'total_surplus_restant',(select coalesce(sum(e_surplus_restant),0) from f),
      'total_comptes_dat',(select coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0) from f),
      'total_adhesions',(select coalesce(sum(nb_adhesions),0) from f),
      'total_lyde_cash',(select coalesce(sum(nb_abonnements_lyde_cash),0) from f),
      -- ---- Nouvelles mesures Lot 7.1 ----
      'total_depot_dat', (select coalesce(sum(montant_depot_dat),0) from f),
      'total_depot_dav', (select coalesce(sum(montant_depot_dav),0) from f),
      'total_depot_pe',  (select coalesce(sum(montant_depot_pe),0) from f),
      -- Réactivations : ALIGNÉ sur l'agent (Lot 5.1) -> seulement les EFFECTIVES (reactif is true)
      'total_reactivations_effectives', (select count(*) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_reactivations_montant',    (select coalesce(sum(r.montant_cotise),0) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_augmentations_nb',      (select count(*) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_augmentations_montant', (select coalesce(sum(greatest(coalesce(au.nouvelle_mise,0)-coalesce(au.ancienne_mise,0),0)),0) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_assurances_nb',         (select coalesce(sum(s.nb),0) from public.assurances_details s join f on f.id = s.fiche_id),
      'total_assurances_montant',    (select coalesce(sum(s.montant),0) from public.assurances_details s join f on f.id = s.fiche_id)
    ),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'agent_id', m.id, 'nom', m.nom, 'prenom', m.prenom, 'role', m.role,
        'est_chef', (m.role = 'chef'),
        'actif', m.est_actif,
        'nb_fiches', (select count(*) from f where f.agent_id = m.id),
        'total_smart', (select coalesce(sum(coalesce(f.montant_smart,f.montant_mobilise,0)),0) from f where f.agent_id = m.id),
        'total_manquant_restant', (select coalesce(sum(f.e_manquant_restant),0) from f where f.agent_id = m.id)
      ) order by m.nom, m.prenom), '[]'::jsonb) from membres m)
  into v_totaux, v_par_membre;

  return jsonb_build_object(
    'ok', true, 'equipe_id', v_equipe,
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts), 'chef_inclus', p_inclure_chef,
    'totaux', v_totaux, 'par_membre', v_par_membre
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.agence_agregats(p_agence_id uuid DEFAULT NULL::uuid, p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text], p_equipe_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_agence uuid; v_moi public.agents; v_totaux jsonb; v_par_equipe jsonb; v_par_membre jsonb;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  v_agence := coalesce(p_agence_id, case when v_moi.role='responsable' then v_moi.agence_id end);
  if v_agence is null then return jsonb_build_object('ok', false, 'erreur', 'Aucune agence déterminée.'); end if;
  if public._peut_lire_agence(v_agence) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  with membres as (
    select a.id, a.nom, a.prenom, a.role, a.equipe_id,
           (a.actif is true and coalesce(a.statut,'')='actif') as est_actif
    from public.agents a
    where a.agence_id = v_agence and a.role in ('agent','chef')
      and (p_equipe_id is null or a.equipe_id = p_equipe_id)
  ),
  f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant,
      m.equipe_id as membre_equipe
    from public.fiches_journalieres fj
    join membres m on m.id = fj.agent_id
    where fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  )
  select
    jsonb_build_object(
      'nb_membres', (select count(*) from membres),
      'nb_membres_actifs', (select count(*) from membres where est_actif),
      'nb_equipes', (select count(distinct equipe_id) from membres where equipe_id is not null),
      'nb_sans_equipe', (select count(*) from membres where equipe_id is null),
      'nb_fiches', (select count(*) from f),
      'total_smart',    (select coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) from f),
      'total_caisse',   (select coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) from f),
      'total_commission',(select coalesce(sum(commission_jour),0) from f),
      'total_manquant', (select coalesce(sum(e_manquant),0) from f),
      'total_surplus',  (select coalesce(sum(e_surplus),0) from f),
      'total_regularise',(select coalesce(sum(montant_regularise),0) from f),
      'total_restant',  (select coalesce(sum(e_manquant_restant),0) from f),
      'total_surplus_restant',(select coalesce(sum(e_surplus_restant),0) from f),
      'total_comptes_dat',(select coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0) from f),
      'total_adhesions',(select coalesce(sum(nb_adhesions),0) from f),
      'total_lyde_cash',(select coalesce(sum(nb_abonnements_lyde_cash),0) from f),
      -- ---- Nouvelles mesures Lot 7.1 ----
      'total_depot_dat', (select coalesce(sum(montant_depot_dat),0) from f),
      'total_depot_dav', (select coalesce(sum(montant_depot_dav),0) from f),
      'total_depot_pe',  (select coalesce(sum(montant_depot_pe),0) from f),
      -- Réactivations : ALIGNÉ sur l'agent (Lot 5.1) -> seulement les EFFECTIVES (reactif is true)
      'total_reactivations_effectives', (select count(*) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_reactivations_montant',    (select coalesce(sum(r.montant_cotise),0) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_augmentations_nb',      (select count(*) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_augmentations_montant', (select coalesce(sum(greatest(coalesce(au.nouvelle_mise,0)-coalesce(au.ancienne_mise,0),0)),0) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_assurances_nb',         (select coalesce(sum(s.nb),0) from public.assurances_details s join f on f.id = s.fiche_id),
      'total_assurances_montant',    (select coalesce(sum(s.montant),0) from public.assurances_details s join f on f.id = s.fiche_id)
    ),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'equipe_id', x.equipe_id, 'equipe_nom', coalesce(eq.nom, 'Sans équipe'),
        'nb_fiches', x.nb, 'total_smart', x.smart, 'total_restant', x.restant
      ) order by coalesce(eq.nom,'zzz')), '[]'::jsonb)
     from (
       select membre_equipe as equipe_id, count(*) as nb,
              coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) as smart,
              coalesce(sum(e_manquant_restant),0) as restant
       from f group by membre_equipe
     ) x left join public.equipes eq on eq.id = x.equipe_id),
    (select coalesce(jsonb_agg(jsonb_build_object(
        'agent_id', m.id, 'nom', m.nom, 'prenom', m.prenom, 'role', m.role,
        'equipe_id', m.equipe_id, 'est_chef', (m.role='chef'), 'actif', m.est_actif,
        'nb_fiches', (select count(*) from f where f.agent_id=m.id),
        'total_smart', (select coalesce(sum(coalesce(f.montant_smart,f.montant_mobilise,0)),0) from f where f.agent_id=m.id),
        'total_manquant_restant', (select coalesce(sum(f.e_manquant_restant),0) from f where f.agent_id=m.id)
      ) order by m.nom, m.prenom), '[]'::jsonb) from membres m)
  into v_totaux, v_par_equipe, v_par_membre;

  return jsonb_build_object(
    'ok', true, 'agence_id', v_agence,
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts),
    'totaux', v_totaux, 'par_equipe', v_par_equipe, 'par_membre', v_par_membre
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.reseau_agregats(p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text], p_agence_id uuid DEFAULT NULL::uuid, p_equipe_id uuid DEFAULT NULL::uuid, p_membre_id uuid DEFAULT NULL::uuid, p_agence_active boolean DEFAULT NULL::boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_moi public.agents;
  v_totaux jsonb; v_par_agence jsonb;
  v_sans constant uuid := '00000000-0000-0000-0000-000000000000';
begin
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if public._peut_lire_reseau() is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  with membres as (
    -- Périmètre = RATTACHEMENT réseau, agents/chefs, agence_id peut être NULL (sans agence),
    -- suspendus conservés (pas de filtre actif sur le membre pour les totaux).
    -- Convention sentinelle sur agence/equipe (+ membre en id normal) + p_agence_active.
    select a.id, a.nom, a.prenom, a.role, a.agence_id, a.equipe_id,
           (a.actif is true and coalesce(a.statut,'')='actif') as est_actif
    from public.agents a
    left join public.agences ag on ag.id = a.agence_id
    where a.role in ('agent','chef')
      and (p_agence_id is null
           or (p_agence_id = v_sans and a.agence_id is null)
           or (p_agence_id <> v_sans and a.agence_id = p_agence_id))
      and (p_equipe_id is null
           or (p_equipe_id = v_sans and a.equipe_id is null)
           or (p_equipe_id <> v_sans and a.equipe_id = p_equipe_id))
      and (p_membre_id is null or a.id = p_membre_id)
      and (p_agence_active is null or coalesce(ag.actif,false) = p_agence_active)
  ),
  f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant,
      m.agence_id as membre_agence
    from public.fiches_journalieres fj
    join membres m on m.id = fj.agent_id
    where fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  ),
  -- Référentiel des agences AFFICHÉES : respecte p_agence_id (sentinelle) + p_agence_active.
  -- Quand p_agence_id vise « sans agence » (v_sans) ou une agence précise, la liste
  -- référentiel se restreint en conséquence.
  agences_ref as (
    select ag.id as agence_id, ag.nom as agence_nom, coalesce(ag.actif,false) as agence_active
    from public.agences ag
    where (p_agence_id is null
           or (p_agence_id = v_sans and false)               -- « sans agence » => aucune agence du référentiel
           or (p_agence_id <> v_sans and ag.id = p_agence_id))
      and (p_agence_active is null or coalesce(ag.actif,false) = p_agence_active)
  )
  select
    jsonb_build_object(
      -- 20 mesures reprises À L'IDENTIQUE du Lot 9 (écarts : montants saisis, fiche v2) :
      'total_smart',    (select coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) from f),
      'total_caisse',   (select coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) from f),
      'total_commission',(select coalesce(sum(commission_jour),0) from f),
      'total_manquant', (select coalesce(sum(e_manquant),0) from f),
      'total_surplus',  (select coalesce(sum(e_surplus),0) from f),
      'total_regularise',(select coalesce(sum(montant_regularise),0) from f),
      'total_restant',  (select coalesce(sum(e_manquant_restant),0) from f),
      'total_surplus_restant',(select coalesce(sum(e_surplus_restant),0) from f),
      'total_comptes_dat',(select coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0) from f),
      'total_adhesions',(select coalesce(sum(nb_adhesions),0) from f),
      'total_lyde_cash',(select coalesce(sum(nb_abonnements_lyde_cash),0) from f),
      'total_depot_dat', (select coalesce(sum(montant_depot_dat),0) from f),
      'total_depot_dav', (select coalesce(sum(montant_depot_dav),0) from f),
      'total_depot_pe',  (select coalesce(sum(montant_depot_pe),0) from f),
      'total_reactivations_effectives', (select count(*) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_reactivations_montant',    (select coalesce(sum(r.montant_cotise),0) from public.reactivations r join f on f.id = r.fiche_id where r.reactif is true),
      'total_augmentations_nb',      (select count(*) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_augmentations_montant', (select coalesce(sum(greatest(coalesce(au.nouvelle_mise,0)-coalesce(au.ancienne_mise,0),0)),0) from public.augmentations_mise au join f on f.id = au.fiche_id),
      'total_assurances_nb',         (select coalesce(sum(s.nb),0) from public.assurances_details s join f on f.id = s.fiche_id),
      'total_assurances_montant',    (select coalesce(sum(s.montant),0) from public.assurances_details s join f on f.id = s.fiche_id),
      -- Compteurs de périmètre réseau (corrigés) :
      'nb_membres', (select count(*) from membres),
      'nb_membres_actifs', (select count(*) from membres where est_actif),
      -- nb_agences renommé/décomposé :
      'nb_agences_referentiel', (select count(*) from public.agences),           -- référentiel complet
      'nb_agences_avec_collecteurs', (select count(distinct agence_id) from membres where agence_id is not null), -- agences présentes chez les membres
      'nb_agences_avec_activite', (select count(distinct membre_agence) from f where membre_agence is not null),  -- agences ayant au moins une fiche
      'nb_sans_agence', (select count(*) from membres where agence_id is null),
      'nb_fiches', (select count(*) from f)
    ),
    -- par_agence : TOUTES les agences du référentiel (même à zéro) via LEFT JOIN
    -- depuis agences_ref vers les agrégats de f, + groupe « Sans agence ».
    (
      select coalesce(jsonb_agg(row order by tri), '[]'::jsonb)
      from (
        -- Agences du référentiel (à zéro incluses)
        select
          jsonb_build_object(
            'agence_id', ar.agence_id,
            'agence_nom', ar.agence_nom,
            'agence_active', ar.agence_active,
            'nb_fiches', coalesce(fa.nb,0),
            'total_smart', coalesce(fa.smart,0),
            'total_caisse', coalesce(fa.caisse,0),
            'total_restant', coalesce(fa.restant,0),
            'total_surplus_restant', coalesce(fa.surplus_restant,0)
          ) as row,
          ar.agence_nom as tri
        from agences_ref ar
        left join (
          select membre_agence as agence_id, count(*) as nb,
                 coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) as smart,
                 coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) as caisse,
                 coalesce(sum(e_manquant_restant),0) as restant,
                 coalesce(sum(e_surplus_restant),0) as surplus_restant
          from f where membre_agence is not null
          group by membre_agence
        ) fa on fa.agence_id = ar.agence_id

        union all

        -- Groupe « Sans agence » (agence_id NULL) : présent seulement s'il y a
        -- des membres/fiches sans agence, et seulement si le filtre p_agence_id
        -- ne cible pas une agence précise (null ou v_sans autorisent le groupe).
        select
          jsonb_build_object(
            'agence_id', null,
            'agence_nom', 'Sans agence',
            'agence_active', false,
            'nb_fiches', s.nb,
            'total_smart', s.smart,
            'total_caisse', s.caisse,
            'total_restant', s.restant,
            'total_surplus_restant', s.surplus_restant
          ) as row,
          'zzz' as tri
        from (
          select count(*) as nb,
                 coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0) as smart,
                 coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0) as caisse,
                 coalesce(sum(e_manquant_restant),0) as restant,
                 coalesce(sum(e_surplus_restant),0) as surplus_restant
          from f where membre_agence is null
        ) s
        where s.nb > 0
          and (p_agence_id is null or p_agence_id = v_sans)   -- une agence précise exclut « Sans agence »
          -- p_agence_active : les membres sans agence ont ag.actif NULL -> coalesce=false,
          -- ils ne sortent que si p_agence_active is null ou false.
          and (p_agence_active is null or p_agence_active = false)
      ) q
    )
  into v_totaux, v_par_agence;

  return jsonb_build_object(
    'ok', true, 'perimetre', 'reseau',
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts),
    'filtres', jsonb_build_object(
      'agence_id', p_agence_id, 'equipe_id', p_equipe_id, 'membre_id', p_membre_id,
      'agence_active', p_agence_active),
    'totaux', v_totaux, 'par_agence', v_par_agence
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- =====================================================================
-- 5) RAPPORTS
-- =====================================================================

CREATE OR REPLACE FUNCTION public.rapport_intervalle(p_agent_id uuid, p_date_debut date, p_date_fin date, p_statuts text[] DEFAULT ARRAY['validee'::text])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_lignes jsonb; v_totaux jsonb; v_agent jsonb; v_react jsonb; v_augm jsonb; v_assur jsonb;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  if not public._peut_lire_agent(p_agent_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  -- UN SEUL WITH englobant les 4 agrégations (corrige PC-EXP-01)
  with f as (
    select fj.*,
      public._fiche_manquant(fj)          as e_manquant,
      public._fiche_surplus(fj)           as e_surplus,
      public._fiche_manquant_restant(fj)  as e_manquant_restant,
      public._fiche_surplus_restant(fj)   as e_surplus_restant
    from public.fiches_journalieres fj
    where fj.agent_id=p_agent_id and fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  ),
  lignes as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', f.date, 'statut', coalesce(f.statut_validation,'en_attente'),
      'smart', coalesce(f.montant_smart,f.montant_mobilise,0),
      'caisse', coalesce(f.montant_caisse,f.montant_rapporte,0),
      'manquant', f.e_manquant,
      'surplus', f.e_surplus,
      'regularise', coalesce(f.montant_regularise,0),
      'restant', f.e_manquant_restant,
      'surplus_restant', f.e_surplus_restant,
      'commission', coalesce(f.commission_jour,0),
      'clients', coalesce(f.nb_clients_parcourus,0),
      'comptes_dat', coalesce(f.comptes_ouverts_dat,f.comptes_ouverts,0),
      'adhesions', coalesce(f.nb_adhesions,0),
      'lyde_cash', coalesce(f.nb_abonnements_lyde_cash,0),
      'reactivations_effectives', (select count(*) from public.reactivations r where r.fiche_id=f.id and r.reactif is true),
      'reactivations_montant', (select coalesce(sum(montant_cotise),0) from public.reactivations r where r.fiche_id=f.id and r.reactif is true),
      'augmentations_nb', (select count(*) from public.augmentations_mise a where a.fiche_id=f.id),
      'augmentations_hausse', (select coalesce(sum(greatest(coalesce(nouvelle_mise,0)-coalesce(ancienne_mise,0),0)),0) from public.augmentations_mise a where a.fiche_id=f.id),
      'assurances_nb', (select coalesce(sum(nb),0) from public.assurances_details s where s.fiche_id=f.id),
      'assurances_montant', (select coalesce(sum(montant),0) from public.assurances_details s where s.fiche_id=f.id),
      'depot_pe', coalesce(f.montant_depot_pe,0), 'depot_dat', coalesce(f.montant_depot_dat,0), 'depot_dav', coalesce(f.montant_depot_dav,0)
    ) order by f.date desc), '[]'::jsonb) as v from f
  ),
  d_react as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', f.date, 'n_client', r.n_client, 'nom_prenom', r.nom_prenom, 'produit', r.produit,
      'mise', r.mise, 'nouvelle_mise', r.nouvelle_mise, 'montant_cotise', r.montant_cotise,
      'reactif', r.reactif, 'commentaire', r.commentaire) order by f.date desc, r.nom_prenom),'[]'::jsonb) as v
    from public.reactivations r join f on f.id = r.fiche_id
  ),
  d_augm as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', f.date, 'nom_client', a.nom_client, 'ancienne_mise', a.ancienne_mise,
      'nouvelle_mise', a.nouvelle_mise, 'hausse', greatest(coalesce(a.nouvelle_mise,0)-coalesce(a.ancienne_mise,0),0),
      'motif', a.motif) order by f.date desc, a.nom_client),'[]'::jsonb) as v
    from public.augmentations_mise a join f on f.id = a.fiche_id
  ),
  d_assur as (
    select coalesce(jsonb_agg(jsonb_build_object(
      'date', f.date, 'type_assurance', s.type_assurance, 'nb', s.nb, 'montant', s.montant)
      order by f.date desc, s.type_assurance),'[]'::jsonb) as v
    from public.assurances_details s join f on f.id = s.fiche_id
  )
  select lignes.v, d_react.v, d_augm.v, d_assur.v
  into v_lignes, v_react, v_augm, v_assur
  from lignes, d_react, d_augm, d_assur;

  -- Totaux via la source unique ; on propage un échec éventuel
  v_totaux := public.agent_agregats(p_agent_id, p_date_debut, p_date_fin, p_statuts);
  if coalesce((v_totaux->>'ok')::boolean, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', coalesce(v_totaux->>'erreur','Échec du calcul des totaux.'));
  end if;

  select jsonb_build_object('nom', nom, 'prenom', prenom) into v_agent from public.agents where id = p_agent_id;

  return jsonb_build_object(
    'ok', true, 'agent', v_agent,
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts),
    'jours_renseignes', jsonb_array_length(v_lignes),
    'lignes', v_lignes,
    'details_reactivations', v_react,
    'details_augmentations', v_augm,
    'details_assurances', v_assur,
    'totaux', v_totaux
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.rapport_equipe(p_equipe_id uuid DEFAULT NULL::uuid, p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text], p_inclure_chef boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_equipe uuid; v_agregats jsonb; v_equipe_nom text; v_agence_nom text;
  v_par_jour jsonb; v_react jsonb; v_augm jsonb; v_assur jsonb;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  v_equipe := coalesce(p_equipe_id, public._mon_equipe_de_chef());
  if v_equipe is null then
    return jsonb_build_object('ok', false, 'erreur', 'Aucune équipe déterminée.');
  end if;
  if public._peut_lire_equipe(v_equipe) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  v_agregats := public.equipe_agregats(v_equipe, p_date_debut, p_date_fin, p_statuts, p_inclure_chef, null);
  if coalesce((v_agregats->>'ok')::boolean, false) is not true then
    return jsonb_build_object('ok', false, 'erreur', coalesce(v_agregats->>'erreur','Échec du calcul des agrégats équipe.'));
  end if;

  select e.nom, ag.nom into v_equipe_nom, v_agence_nom
  from public.equipes e left join public.agences ag on ag.id = e.agence_id
  where e.id = v_equipe;

  with membres as (
    select a.id from public.agents a
    where a.equipe_id = v_equipe and a.role in ('agent','chef')
      and (p_inclure_chef or a.role <> 'chef')
  ),
  f as (
    select fj.*,
      public._fiche_manquant(fj) as e_manquant,
      public._fiche_surplus(fj)  as e_surplus
    from public.fiches_journalieres fj
    join membres m on m.id = fj.agent_id
    where fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
  )
  select coalesce(jsonb_agg(j order by (j->>'date') desc), '[]'::jsonb)
  into v_par_jour
  from (
    select jsonb_build_object(
      'date', f.date, 'nb_fiches', count(*),
      'smart', coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0),
      'caisse', coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0),
      'manquant', coalesce(sum(e_manquant),0),
      'surplus', coalesce(sum(e_surplus),0),
      'commission', coalesce(sum(commission_jour),0),
      'comptes_dat', coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0),
      'adhesions', coalesce(sum(nb_adhesions),0)
    ) as j
    from f group by f.date
  ) t;

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom,
    'n_client', r.n_client, 'nom_prenom', r.nom_prenom, 'produit', r.produit,
    'mise', r.mise, 'nouvelle_mise', r.nouvelle_mise, 'montant_cotise', r.montant_cotise,
    'reactif', r.reactif, 'commentaire', r.commentaire) order by f.date desc, ag.nom),'[]'::jsonb)
  into v_react
  from public.reactivations r
  join public.fiches_journalieres f on f.id = r.fiche_id
  join public.agents ag on ag.id = f.agent_id
  where ag.equipe_id = v_equipe and ag.role in ('agent','chef') and (p_inclure_chef or ag.role <> 'chef')
    and f.date between p_date_debut and p_date_fin
    and coalesce(f.statut_validation,'en_attente') = any(p_statuts);

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom,
    'nom_client', a.nom_client, 'ancienne_mise', a.ancienne_mise, 'nouvelle_mise', a.nouvelle_mise,
    'hausse', greatest(coalesce(a.nouvelle_mise,0)-coalesce(a.ancienne_mise,0),0), 'motif', a.motif)
    order by f.date desc, ag.nom),'[]'::jsonb)
  into v_augm
  from public.augmentations_mise a
  join public.fiches_journalieres f on f.id = a.fiche_id
  join public.agents ag on ag.id = f.agent_id
  where ag.equipe_id = v_equipe and ag.role in ('agent','chef') and (p_inclure_chef or ag.role <> 'chef')
    and f.date between p_date_debut and p_date_fin
    and coalesce(f.statut_validation,'en_attente') = any(p_statuts);

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom,
    'type_assurance', s.type_assurance, 'nb', s.nb, 'montant', s.montant)
    order by f.date desc, ag.nom),'[]'::jsonb)
  into v_assur
  from public.assurances_details s
  join public.fiches_journalieres f on f.id = s.fiche_id
  join public.agents ag on ag.id = f.agent_id
  where ag.equipe_id = v_equipe and ag.role in ('agent','chef') and (p_inclure_chef or ag.role <> 'chef')
    and f.date between p_date_debut and p_date_fin
    and coalesce(f.statut_validation,'en_attente') = any(p_statuts);

  return jsonb_build_object(
    'ok', true,
    'equipe', jsonb_build_object('id', v_equipe, 'nom', v_equipe_nom, 'agence', v_agence_nom),
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts), 'chef_inclus', p_inclure_chef,
    'synthese', v_agregats->'totaux',
    'par_membre', v_agregats->'par_membre',
    'par_jour', v_par_jour,
    'details_reactivations', v_react,
    'details_augmentations', v_augm,
    'details_assurances', v_assur
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.rapport_agence(p_agence_id uuid DEFAULT NULL::uuid, p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_agence uuid; v_moi public.agents; v_agregats jsonb; v_agence_nom text;
  v_par_jour jsonb; v_react jsonb; v_augm jsonb; v_assur jsonb;
begin
  v_moi := public._agent_courant();
  if v_moi.id is null then return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.'); end if;
  v_agence := coalesce(p_agence_id, case when v_moi.role='responsable' then v_moi.agence_id end);
  if v_agence is null then return jsonb_build_object('ok', false, 'erreur', 'Aucune agence déterminée.'); end if;
  if public._peut_lire_agence(v_agence) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.'); end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.'); end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.'); end if;

  v_agregats := public.agence_agregats(v_agence, p_date_debut, p_date_fin, p_statuts, null);
  if coalesce((v_agregats->>'ok')::boolean,false) is not true then
    return jsonb_build_object('ok', false, 'erreur', coalesce(v_agregats->>'erreur','Échec agrégats agence.'));
  end if;

  select nom into v_agence_nom from public.agences where id = v_agence;

  with membres as (
    select a.id from public.agents a where a.agence_id=v_agence and a.role in ('agent','chef')
  ),
  f as (
    select fj.*,
      public._fiche_manquant(fj) as e_manquant,
      public._fiche_surplus(fj)  as e_surplus
    from public.fiches_journalieres fj join membres m on m.id=fj.agent_id
    where fj.date between p_date_debut and p_date_fin and coalesce(fj.statut_validation,'en_attente')=any(p_statuts)
  )
  select coalesce(jsonb_agg(j order by (j->>'date') desc),'[]'::jsonb) into v_par_jour
  from (
    select jsonb_build_object(
      'date', f.date, 'nb_fiches', count(*),
      'smart', coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0),
      'caisse', coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0),
      'manquant', coalesce(sum(e_manquant),0),
      'surplus', coalesce(sum(e_surplus),0),
      'commission', coalesce(sum(commission_jour),0),
      'comptes_dat', coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0),
      'adhesions', coalesce(sum(nb_adhesions),0)
    ) as j from f group by f.date
  ) t;

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom, 'equipe_id', ag.equipe_id,
    'n_client', r.n_client, 'nom_prenom', r.nom_prenom, 'produit', r.produit,
    'mise', r.mise, 'nouvelle_mise', r.nouvelle_mise, 'montant_cotise', r.montant_cotise,
    'reactif', r.reactif) order by f.date desc, ag.nom),'[]'::jsonb) into v_react
  from public.reactivations r
  join public.fiches_journalieres f on f.id=r.fiche_id
  join public.agents ag on ag.id=f.agent_id
  where ag.agence_id=v_agence and ag.role in ('agent','chef')
    and f.date between p_date_debut and p_date_fin and coalesce(f.statut_validation,'en_attente')=any(p_statuts);

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom, 'equipe_id', ag.equipe_id,
    'nom_client', a.nom_client, 'ancienne_mise', a.ancienne_mise, 'nouvelle_mise', a.nouvelle_mise,
    'hausse', greatest(coalesce(a.nouvelle_mise,0)-coalesce(a.ancienne_mise,0),0), 'motif', a.motif)
    order by f.date desc, ag.nom),'[]'::jsonb) into v_augm
  from public.augmentations_mise a
  join public.fiches_journalieres f on f.id=a.fiche_id
  join public.agents ag on ag.id=f.agent_id
  where ag.agence_id=v_agence and ag.role in ('agent','chef')
    and f.date between p_date_debut and p_date_fin and coalesce(f.statut_validation,'en_attente')=any(p_statuts);

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom, 'equipe_id', ag.equipe_id,
    'type_assurance', s.type_assurance, 'nb', s.nb, 'montant', s.montant)
    order by f.date desc, ag.nom),'[]'::jsonb) into v_assur
  from public.assurances_details s
  join public.fiches_journalieres f on f.id=s.fiche_id
  join public.agents ag on ag.id=f.agent_id
  where ag.agence_id=v_agence and ag.role in ('agent','chef')
    and f.date between p_date_debut and p_date_fin and coalesce(f.statut_validation,'en_attente')=any(p_statuts);

  return jsonb_build_object(
    'ok', true,
    'agence', jsonb_build_object('id', v_agence, 'nom', v_agence_nom),
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts),
    'synthese', v_agregats->'totaux',
    'par_equipe', v_agregats->'par_equipe',
    'par_membre', v_agregats->'par_membre',
    'par_jour', v_par_jour,
    'details_reactivations', v_react,
    'details_augmentations', v_augm,
    'details_assurances', v_assur
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.rapport_reseau(p_date_debut date DEFAULT (date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone))::date, p_date_fin date DEFAULT ((date_trunc('month'::text, (CURRENT_DATE)::timestamp with time zone) + '1 mon -1 days'::interval))::date, p_statuts text[] DEFAULT ARRAY['validee'::text], p_agence_id uuid DEFAULT NULL::uuid, p_equipe_id uuid DEFAULT NULL::uuid, p_membre_id uuid DEFAULT NULL::uuid, p_agence_active boolean DEFAULT NULL::boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_agregats jsonb; v_par_jour jsonb; v_par_equipe jsonb; v_par_membre jsonb;
  v_react jsonb; v_augm jsonb; v_assur jsonb;
  v_sans constant uuid := '00000000-0000-0000-0000-000000000000';
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.'); end if;
  if public._peut_lire_reseau() is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.'); end if;
  if p_date_debut is null or p_date_fin is null or p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.'); end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.'); end if;

  -- synthese + par_agence : délégués à reseau_agregats AVEC les filtres.
  v_agregats := public.reseau_agregats(
    p_date_debut, p_date_fin, p_statuts,
    p_agence_id, p_equipe_id, p_membre_id, p_agence_active);
  if coalesce((v_agregats->>'ok')::boolean,false) is not true then
    return jsonb_build_object('ok', false, 'erreur', coalesce(v_agregats->>'erreur','Échec agrégats réseau.'));
  end if;

  -- TODO plafond volume si besoin : les détails ci-dessous restent en un seul JSON
  -- (pas de plafond dur ici). Limiter la période appelante pour de gros volumes.

  -- Périmètre membres commun (convention sentinelle + p_agence_active).
  with membres as (
    select a.id, a.nom, a.prenom, a.role, a.agence_id, a.equipe_id
    from public.agents a
    left join public.agences ag on ag.id = a.agence_id
    where a.role in ('agent','chef')
      and (p_agence_id is null
           or (p_agence_id = v_sans and a.agence_id is null)
           or (p_agence_id <> v_sans and a.agence_id = p_agence_id))
      and (p_equipe_id is null
           or (p_equipe_id = v_sans and a.equipe_id is null)
           or (p_equipe_id <> v_sans and a.equipe_id = p_equipe_id))
      and (p_membre_id is null or a.id = p_membre_id)
      and (p_agence_active is null or coalesce(ag.actif,false) = p_agence_active)
  ),
  f as (
    select fj.*, m.nom as m_nom, m.prenom as m_prenom, m.role as m_role,
           m.agence_id as m_agence_id, m.equipe_id as m_equipe_id,
           public._fiche_manquant(fj)          as e_manquant,
           public._fiche_surplus(fj)           as e_surplus,
           public._fiche_manquant_restant(fj)  as e_manquant_restant
    from public.fiches_journalieres fj
    join membres m on m.id=fj.agent_id
    where fj.date between p_date_debut and p_date_fin
      and coalesce(fj.statut_validation,'en_attente')=any(p_statuts)
  )
  select
    -- par_jour (tri desc)
    (
      select coalesce(jsonb_agg(j order by (j->>'date') desc),'[]'::jsonb)
      from (
        select jsonb_build_object(
          'date', f.date, 'nb_fiches', count(*),
          'smart', coalesce(sum(coalesce(montant_smart,montant_mobilise,0)),0),
          'caisse', coalesce(sum(coalesce(montant_caisse,montant_rapporte,0)),0),
          'manquant', coalesce(sum(e_manquant),0),
          'surplus', coalesce(sum(e_surplus),0),
          'commission', coalesce(sum(commission_jour),0),
          'comptes_dat', coalesce(sum(coalesce(comptes_ouverts_dat,comptes_ouverts,0)),0),
          'adhesions', coalesce(sum(nb_adhesions),0)
        ) as j from f group by f.date
      ) t
    ),
    -- par_equipe : SMART/restant par équipe. Agence via equipes.agence_id ;
    -- « Sans équipe » groupé par agence (clé = agence du membre), comme le classement.
    (
      select coalesce(jsonb_agg(row order by tri desc),'[]'::jsonb)
      from (
        select jsonb_build_object(
                 'equipe_id', r.equipe_id,
                 'equipe_nom', r.equipe_nom,
                 'agence_id', r.agence_id,
                 'total_smart', r.total_smart,
                 'total_manquant_restant', r.total_restant
               ) as row,
               r.total_smart as tri
        from (
          select
            f.m_equipe_id as equipe_id,
            case when f.m_equipe_id is null then 'Sans équipe' else coalesce(eq.nom,'Sans équipe') end as equipe_nom,
            case when f.m_equipe_id is null then f.m_agence_id else eq.agence_id end as agence_id,
            coalesce(sum(coalesce(f.montant_smart,f.montant_mobilise,0)),0) as total_smart,
            coalesce(sum(f.e_manquant_restant),0) as total_restant
          from f
          left join public.equipes eq on eq.id = f.m_equipe_id
          group by f.m_equipe_id,
                   case when f.m_equipe_id is null then 'Sans équipe' else coalesce(eq.nom,'Sans équipe') end,
                   case when f.m_equipe_id is null then f.m_agence_id else eq.agence_id end
        ) r
      ) q
    ),
    -- par_membre : par collaborateur.
    (
      select coalesce(jsonb_agg(jsonb_build_object(
                'agent_id', r.agent_id, 'nom', r.nom, 'prenom', r.prenom, 'role', r.role,
                'agence_id', r.agence_id, 'equipe_id', r.equipe_id,
                'total_smart', r.total_smart, 'total_manquant_restant', r.total_restant
              ) order by r.total_smart desc, r.nom asc, r.prenom asc, r.agent_id asc),'[]'::jsonb)
      from (
        select f.agent_id, f.m_nom as nom, f.m_prenom as prenom, f.m_role as role,
               f.m_agence_id as agence_id, f.m_equipe_id as equipe_id,
               coalesce(sum(coalesce(f.montant_smart,f.montant_mobilise,0)),0) as total_smart,
               coalesce(sum(f.e_manquant_restant),0) as total_restant
        from f
        group by f.agent_id, f.m_nom, f.m_prenom, f.m_role, f.m_agence_id, f.m_equipe_id
      ) r
    )
  into v_par_jour, v_par_equipe, v_par_membre;

  -- Détails export (mêmes filtres sentinelle + p_agence_active). Tri desc.
  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom, 'equipe_id', ag.equipe_id,
    'agence_id', ag.agence_id, 'agence_nom', coalesce(agn.nom,'Sans agence'),
    'n_client', r.n_client, 'nom_prenom', r.nom_prenom, 'produit', r.produit,
    'mise', r.mise, 'nouvelle_mise', r.nouvelle_mise, 'montant_cotise', r.montant_cotise,
    'reactif', r.reactif) order by f.date desc, ag.nom),'[]'::jsonb) into v_react
  from public.reactivations r
  join public.fiches_journalieres f on f.id=r.fiche_id
  join public.agents ag on ag.id=f.agent_id
  left join public.agences agn on agn.id=ag.agence_id
  where ag.role in ('agent','chef')
    and (p_agence_id is null
         or (p_agence_id = v_sans and ag.agence_id is null)
         or (p_agence_id <> v_sans and ag.agence_id = p_agence_id))
    and (p_equipe_id is null
         or (p_equipe_id = v_sans and ag.equipe_id is null)
         or (p_equipe_id <> v_sans and ag.equipe_id = p_equipe_id))
    and (p_membre_id is null or ag.id = p_membre_id)
    and (p_agence_active is null or coalesce(agn.actif,false) = p_agence_active)
    and f.date between p_date_debut and p_date_fin
    and coalesce(f.statut_validation,'en_attente')=any(p_statuts);

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom, 'equipe_id', ag.equipe_id,
    'agence_id', ag.agence_id, 'agence_nom', coalesce(agn.nom,'Sans agence'),
    'nom_client', a.nom_client, 'ancienne_mise', a.ancienne_mise, 'nouvelle_mise', a.nouvelle_mise,
    'hausse', greatest(coalesce(a.nouvelle_mise,0)-coalesce(a.ancienne_mise,0),0), 'motif', a.motif)
    order by f.date desc, ag.nom),'[]'::jsonb) into v_augm
  from public.augmentations_mise a
  join public.fiches_journalieres f on f.id=a.fiche_id
  join public.agents ag on ag.id=f.agent_id
  left join public.agences agn on agn.id=ag.agence_id
  where ag.role in ('agent','chef')
    and (p_agence_id is null
         or (p_agence_id = v_sans and ag.agence_id is null)
         or (p_agence_id <> v_sans and ag.agence_id = p_agence_id))
    and (p_equipe_id is null
         or (p_equipe_id = v_sans and ag.equipe_id is null)
         or (p_equipe_id <> v_sans and ag.equipe_id = p_equipe_id))
    and (p_membre_id is null or ag.id = p_membre_id)
    and (p_agence_active is null or coalesce(agn.actif,false) = p_agence_active)
    and f.date between p_date_debut and p_date_fin
    and coalesce(f.statut_validation,'en_attente')=any(p_statuts);

  select coalesce(jsonb_agg(jsonb_build_object(
    'date', f.date, 'membre', ag.prenom||' '||ag.nom, 'equipe_id', ag.equipe_id,
    'agence_id', ag.agence_id, 'agence_nom', coalesce(agn.nom,'Sans agence'),
    'type_assurance', s.type_assurance, 'nb', s.nb, 'montant', s.montant)
    order by f.date desc, ag.nom),'[]'::jsonb) into v_assur
  from public.assurances_details s
  join public.fiches_journalieres f on f.id=s.fiche_id
  join public.agents ag on ag.id=f.agent_id
  left join public.agences agn on agn.id=ag.agence_id
  where ag.role in ('agent','chef')
    and (p_agence_id is null
         or (p_agence_id = v_sans and ag.agence_id is null)
         or (p_agence_id <> v_sans and ag.agence_id = p_agence_id))
    and (p_equipe_id is null
         or (p_equipe_id = v_sans and ag.equipe_id is null)
         or (p_equipe_id <> v_sans and ag.equipe_id = p_equipe_id))
    and (p_membre_id is null or ag.id = p_membre_id)
    and (p_agence_active is null or coalesce(agn.actif,false) = p_agence_active)
    and f.date between p_date_debut and p_date_fin
    and coalesce(f.statut_validation,'en_attente')=any(p_statuts);

  return jsonb_build_object(
    'ok', true, 'perimetre', 'reseau',
    'periode', jsonb_build_object('debut', p_date_debut, 'fin', p_date_fin),
    'statuts', to_jsonb(p_statuts),
    'filtres', jsonb_build_object(
      'agence_id', p_agence_id, 'equipe_id', p_equipe_id, 'membre_id', p_membre_id,
      'agence_active', p_agence_active),
    'synthese', v_agregats->'totaux',
    'par_agence', v_agregats->'par_agence',
    'par_jour', v_par_jour,
    'par_equipe', v_par_equipe,
    'par_membre', v_par_membre,
    'details_reactivations', v_react,
    'details_augmentations', v_augm,
    'details_assurances', v_assur
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

CREATE OR REPLACE FUNCTION public.rapport_fiche_journaliere(p_fiche_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_fiche record; v_ecart numeric; v_valideur jsonb; v_agent_id uuid;
begin
  if public._agent_courant_id() is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;

  select f.agent_id into v_agent_id from public.fiches_journalieres f where f.id = p_fiche_id;
  if v_agent_id is null then return jsonb_build_object('ok', false, 'erreur', 'Fiche introuvable.'); end if;
  -- Périmètre = équipe/agence ACTUELLE de l'agent propriétaire (cohérent avec les autres RPC)
  if not public._peut_lire_agent(v_agent_id) then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;

  select f.*,
         public._fiche_manquant(f)          as e_manquant,
         public._fiche_surplus(f)           as e_surplus,
         public._fiche_manquant_restant(f)  as e_manquant_restant,
         public._fiche_surplus_restant(f)   as e_surplus_restant,
         a.nom as agent_nom, a.prenom as agent_prenom,
         a.agence_id as agent_agence_id, a.equipe_id as agent_equipe_id,
         ag.nom as agence_nom, eq.nom as equipe_nom, z.nom as zone_nom, z.numero as zone_numero
  into v_fiche
  from public.fiches_journalieres f
  join public.agents a on a.id = f.agent_id
  left join public.agences ag on ag.id = a.agence_id
  left join public.equipes eq on eq.id = f.equipe_id     -- équipe HISTORIQUE de la fiche (affichage)
  left join public.zones z on z.id = f.zone_id
  where f.id = p_fiche_id;

  -- Écart net = manquant saisi − surplus saisi (= SMART − caisse pour l'historique).
  v_ecart := v_fiche.e_manquant - v_fiche.e_surplus;

  if v_fiche.valide_par is not null then
    select jsonb_build_object('nom', nom, 'prenom', prenom) into v_valideur
    from public.agents where id = v_fiche.valide_par;
  end if;

  return jsonb_build_object(
    'ok', true,
    'entete', jsonb_build_object(
      'agent', v_fiche.agent_prenom || ' ' || v_fiche.agent_nom,
      'agence', v_fiche.agence_nom, 'equipe', v_fiche.equipe_nom,
      'zone', case when v_fiche.zone_numero is not null
                   then 'Zone ' || v_fiche.zone_numero || coalesce(' — ' || v_fiche.zone_nom,'') end,
      'date', v_fiche.date, 'heure_soumission', v_fiche.heure_soumission,
      'statut', coalesce(v_fiche.statut_validation,'en_attente'),
      'valideur', v_valideur, 'commentaire_chef', v_fiche.commentaire_chef
    ),
    'montants', jsonb_build_object(
      'smart', coalesce(v_fiche.montant_smart, v_fiche.montant_mobilise, 0),
      'caisse', coalesce(v_fiche.montant_caisse, v_fiche.montant_rapporte, 0),
      'ecart_initial', v_ecart,
      'type_ecart', case when v_fiche.e_manquant > 0 and v_fiche.e_surplus > 0 then 'mixte'
                         when v_fiche.e_manquant > 0 then 'manquant'
                         when v_fiche.e_surplus > 0 then 'surplus' else 'ok' end,
      'regularise', coalesce(v_fiche.montant_regularise,0),
      -- restant = restant MANQUANT ; surplus_restant = restant SURPLUS (jamais mélangés)
      'restant', v_fiche.e_manquant_restant,
      'surplus_restant', v_fiche.e_surplus_restant,
      'commission', coalesce(v_fiche.commission_jour,0)
    ),
    'activite', jsonb_build_object(
      'comptes_dat', coalesce(v_fiche.comptes_ouverts_dat, v_fiche.comptes_ouverts, 0),
      'comptes_actives', coalesce(v_fiche.comptes_actives,0),
      'clients_parcourus', coalesce(v_fiche.nb_clients_parcourus,0),
      'adhesions', coalesce(v_fiche.nb_adhesions,0),
      'lyde_cash', coalesce(v_fiche.nb_abonnements_lyde_cash,0),
      'depot_pe', coalesce(v_fiche.montant_depot_pe,0),
      'depot_dat', coalesce(v_fiche.montant_depot_dat,0),
      'depot_dav', coalesce(v_fiche.montant_depot_dav,0)
    ),
    'reactivations', (select coalesce(jsonb_agg(to_jsonb(r) order by r.nom_prenom),'[]'::jsonb)
                      from public.reactivations r where r.fiche_id = p_fiche_id),
    'augmentations', (select coalesce(jsonb_agg(to_jsonb(a) order by a.nom_client),'[]'::jsonb)
                      from public.augmentations_mise a where a.fiche_id = p_fiche_id),
    'assurances', (select coalesce(jsonb_agg(to_jsonb(s)),'[]'::jsonb)
                   from public.assurances_details s where s.fiche_id = p_fiche_id),
    'observations', v_fiche.observations
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- =====================================================================
-- 6) ÉCARTS OUVERTS
-- =====================================================================

CREATE OR REPLACE FUNCTION public.ecarts_ouverts(p_type text DEFAULT 'manquant'::text, p_date_debut date DEFAULT NULL::date, p_date_fin date DEFAULT NULL::date, p_agence_id uuid DEFAULT NULL::uuid, p_equipe_id uuid DEFAULT NULL::uuid, p_membre_id uuid DEFAULT NULL::uuid, p_agence_active boolean DEFAULT NULL::boolean, p_page integer DEFAULT 1, p_taille integer DEFAULT 20)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_moi public.agents;
  v_perimetre text;
  v_offset int;
  v_nul constant uuid := '00000000-0000-0000-0000-000000000000';
  v_total int;             -- nb lignes du type sélectionné (= nb_lignes_selection)
  v_nb_manq int; v_nb_surp int;
  v_tot_manq numeric; v_tot_surp numeric;
  v_lignes jsonb;
begin
  -- Compte appelant.
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;

  -- Type d'écart (rejeter NULL via test explicite).
  if p_type is null or p_type not in ('manquant','surplus','tous') then
    return jsonb_build_object('ok', false, 'erreur', 'Type invalide.');
  end if;

  -- Dates optionnelles : si les deux fournies et incohérentes -> erreur.
  if p_date_debut is not null and p_date_fin is not null and p_date_fin < p_date_debut then
    return jsonb_build_object('ok', false, 'erreur', 'Intervalle de dates invalide.');
  end if;

  -- Périmètre selon rôle + refus PC-RLS-01 (périmètre NULL).
  if v_moi.role in ('admin','dg') then
    v_perimetre := 'reseau';
  elsif v_moi.role = 'responsable' then
    if v_moi.agence_id is null then
      return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé : responsable sans agence.');
    end if;
    v_perimetre := 'agence';
  elsif v_moi.role = 'chef' then
    if v_moi.equipe_id is null then
      return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé : chef sans équipe.');
    end if;
    v_perimetre := 'equipe';
  else
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;

  -- Pagination bornée.
  p_page   := greatest(coalesce(p_page,1), 1);
  p_taille := least(greatest(coalesce(p_taille,20), 1), 100);
  v_offset := (p_page - 1) * p_taille;

  -- CTE de base : fiches VALIDÉES du périmètre (rôle) ET des filtres (sentinelle),
  -- combinés par AND. Restants calculés sur les montants saisis (fiche v2), par type.
  with base as (
    select
      fj.id as fiche_id,
      fj.agent_id,
      a.nom, a.prenom,
      a.agence_id, coalesce(ag.nom,'Sans agence') as agence_nom,
      a.equipe_id,
      fj.date, fj.heure_soumission,
      (current_date - fj.date) as anciennete_jours,
      coalesce(fj.statut_validation,'en_attente') as statut,
      coalesce(fj.montant_smart, fj.montant_mobilise, 0) as smart,
      coalesce(fj.montant_caisse, fj.montant_rapporte, 0) as caisse,
      (public._fiche_manquant(fj) - public._fiche_surplus(fj)) as ecart,
      fj.manquant_regle,
      coalesce(fj.montant_regularise, 0) as montant_regularise,
      -- Restants (never negative) :
      public._fiche_manquant_restant(fj) as manquant_restant,
      public._fiche_surplus_restant(fj)  as surplus_restant
    from public.fiches_journalieres fj
    join public.agents a on a.id = fj.agent_id
    left join public.agences ag on ag.id = a.agence_id
    where a.role in ('agent','chef')
      -- CHOIX MÉTIER : écart officiel = fiche validée uniquement.
      and coalesce(fj.statut_validation,'en_attente') = 'validee'
      -- Périmètre du rôle (prime toujours) : ÉGALITÉ STRICTE (PC-RLS-01).
      and (
        v_perimetre = 'reseau'
        or (v_perimetre = 'agence'  and a.agence_id = v_moi.agence_id)
        or (v_perimetre = 'equipe'  and a.equipe_id = v_moi.equipe_id)
      )
      -- Filtre agence active (via agences.actif) :
      and (p_agence_active is null or coalesce(ag.actif, false) = p_agence_active)
      -- Filtres sentinelle (AND, restreignent DANS le périmètre) :
      and (
        p_agence_id is null
        or (p_agence_id = v_nul and a.agence_id is null)
        or (p_agence_id <> v_nul and a.agence_id = p_agence_id)
      )
      and (
        p_equipe_id is null
        or (p_equipe_id = v_nul and a.equipe_id is null)
        or (p_equipe_id <> v_nul and a.equipe_id = p_equipe_id)
      )
      and (
        p_membre_id is null
        or (p_membre_id = v_nul and false)   -- un membre "nul" n'existe pas
        or (p_membre_id <> v_nul and a.id = p_membre_id)
      )
      -- Dates optionnelles :
      and (p_date_debut is null or fj.date >= p_date_debut)
      and (p_date_fin   is null or fj.date <= p_date_fin)
  ),
  -- Sélection selon p_type (pour la liste paginée et nb_lignes_selection).
  ouverts as (
    select * from base
    where (p_type = 'manquant' and manquant_restant > 0)
       or (p_type = 'surplus'  and surplus_restant  > 0)
       or (p_type = 'tous'     and (manquant_restant > 0 or surplus_restant > 0))
  )
  select
    -- total_filtre / nb_lignes_selection : lignes du type sélectionné.
    (select count(*) from ouverts),
    -- Compteurs des DEUX signes sur le PÉRIMÈTRE (base), indépendants de p_type.
    (select count(*) from base where manquant_restant > 0),
    (select count(*) from base where surplus_restant > 0),
    (select coalesce(sum(manquant_restant), 0) from base),
    (select coalesce(sum(surplus_restant), 0) from base),
    -- Liste paginée : tri restant desc puis date desc (tri: 'restant_desc').
    (select coalesce(jsonb_agg(j order by j_rest desc, j_date desc, j_heure desc nulls last, j_fiche desc), '[]'::jsonb)
     from (
       select
         jsonb_build_object(
           'fiche_id', o.fiche_id,
           'agent_id', o.agent_id,
           'nom', o.nom,
           'prenom', o.prenom,
           'agence_id', o.agence_id,
           'agence_nom', o.agence_nom,
           'equipe_id', o.equipe_id,
           'date', o.date,
           'heure_soumission', o.heure_soumission,
           'anciennete_jours', o.anciennete_jours,
           'statut', o.statut,
           'smart', o.smart,
           'caisse', o.caisse,
           'ecart', o.ecart,
           'manquant_restant', o.manquant_restant,
           'surplus_restant', o.surplus_restant,
           'montant_regularise', o.montant_regularise,
           'manquant_regle', o.manquant_regle
         ) as j,
         greatest(o.manquant_restant, o.surplus_restant) as j_rest,
         o.date as j_date,
         o.heure_soumission as j_heure,
         o.fiche_id as j_fiche
       from ouverts o
       order by greatest(o.manquant_restant, o.surplus_restant) desc,
                o.date desc, o.heure_soumission desc nulls last, o.fiche_id desc
       limit p_taille offset v_offset
     ) paged)
  into v_total, v_nb_manq, v_nb_surp, v_tot_manq, v_tot_surp, v_lignes;

  return jsonb_build_object(
    'ok', true,
    'perimetre', v_perimetre,
    'type', p_type,
    'tri', 'restant_desc',
    'page', p_page,
    'taille', p_taille,
    'total_filtre', v_total,           -- pagination : nb lignes de la sélection p_type
    'nb_lignes_selection', v_total,    -- alias explicite (= lignes du type sélectionné)
    'compteurs', jsonb_build_object(
      -- Cartes manquant/surplus INDÉPENDANTES du type sélectionné (sur le périmètre).
      'nb_manquants_ouverts', v_nb_manq,
      'nb_surplus_ouverts', v_nb_surp,
      'total_manquant_restant', v_tot_manq,
      'total_surplus_restant', v_tot_surp
    ),
    'filtres', jsonb_build_object(
      'type', p_type,
      'date_debut', p_date_debut,
      'date_fin', p_date_fin,
      'agence_id', p_agence_id,
      'equipe_id', p_equipe_id,
      'membre_id', p_membre_id,
      'agence_active', p_agence_active
    ),
    'ecarts', v_lignes
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- =====================================================================
-- 7) RAPPORT OBJECTIFS PAR PÉRIODE (Stats → Objectifs consolidés)
--    Seul le bloc « niveau agent » (fids / fic) change : écarts caisse sur montants saisis.
-- =====================================================================

CREATE OR REPLACE FUNCTION public.rapport_objectifs_periode(p_mesure text, p_niveau text, p_periodicite text, p_date_reference date DEFAULT CURRENT_DATE, p_agence_id uuid DEFAULT NULL::uuid, p_statuts text[] DEFAULT ARRAY['validee'::text], p_comptes text DEFAULT 'tous'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_moi         public.agents;
  v_role        text;
  v_mon_agence  uuid;
  v_agence_scope uuid;
  v_smart       boolean := (p_mesure = 'cible_montant_smart');
  v_libelle     text;
  v_dd          date;   -- borne début période
  v_df          date;   -- borne fin période
  v_arrete      date;   -- date d'arrêt du réalisé (null si futur)
  v_mois        int;
  v_annee       int;
  v_lignes      jsonb := '[]'::jsonb;
  v_total       jsonb;
  v_incomplets  boolean := false;
  v_comptes     text;
  v_mesures     text[] := array[
    'cible_montant_smart','cible_montant_caisse','cible_commissions','cible_comptes_dat',
    'cible_adhesions','cible_lyde_cash','cible_reactivations_nb','cible_reactivations_montant',
    'cible_augmentations_nb','cible_augmentations_montant','cible_assurances_nb','cible_assurances_montant',
    'cible_depot_dat','cible_depot_dav','cible_depot_pe'];
begin
  -- Garde appelant.
  v_moi := public._agent_courant();
  if v_moi.id is null then
    return jsonb_build_object('ok', false, 'erreur', 'Compte introuvable, inactif ou suspendu.');
  end if;
  v_role := v_moi.role; v_mon_agence := v_moi.agence_id;
  if v_role not in ('admin','dg','responsable') then
    return jsonb_build_object('ok', false, 'erreur', 'Accès non autorisé.');
  end if;

  -- Validation paramètres.
  if p_mesure is null or not (p_mesure = any(v_mesures)) then
    return jsonb_build_object('ok', false, 'erreur', 'Mesure invalide.');
  end if;
  if p_niveau is null or p_niveau not in ('agent','agence','global') then
    return jsonb_build_object('ok', false, 'erreur', 'Niveau invalide.');
  end if;
  if p_periodicite is null or p_periodicite not in ('journalier','mensuel','annuel') then
    return jsonb_build_object('ok', false, 'erreur', 'Périodicité invalide.');
  end if;
  if p_date_reference is null then
    return jsonb_build_object('ok', false, 'erreur', 'Date de référence requise.');
  end if;
  if public._statuts_valides(p_statuts) is not true then
    return jsonb_build_object('ok', false, 'erreur', 'Statuts invalides.');
  end if;

  -- Accès par niveau/rôle.
  if p_niveau = 'global' then
    if v_role not in ('admin','dg') then
      return jsonb_build_object('ok', false, 'erreur', 'Rapport société réservé à la direction.');
    end if;
    if p_agence_id is not null then
      return jsonb_build_object('ok', false, 'erreur', 'Le rapport société ne prend pas d''agence.');
    end if;
    v_agence_scope := null;
  else
    if v_role = 'responsable' then
      if v_mon_agence is null then
        return jsonb_build_object('ok', false, 'erreur', 'Responsable sans agence de rattachement.');
      end if;
      if p_agence_id is not null and p_agence_id is distinct from v_mon_agence then
        return jsonb_build_object('ok', false, 'erreur', 'Accès limité à votre agence.');
      end if;
      v_agence_scope := v_mon_agence;
    else
      v_agence_scope := p_agence_id; -- admin/dg : null = tout
    end if;
  end if;

  -- Filtre comptes : forcé 'tous' pour agence/global (périmètre de la cible).
  if p_niveau in ('agence','global') then
    v_comptes := 'tous';
  else
    if p_comptes is null or p_comptes not in ('actif','inactif','tous') then
      return jsonb_build_object('ok', false, 'erreur', 'Filtre comptes invalide.');
    end if;
    v_comptes := p_comptes;
  end if;

  -- Bornes calendaires complètes de la période.
  v_mois  := extract(month from p_date_reference)::int;
  v_annee := extract(year  from p_date_reference)::int;
  if p_periodicite = 'journalier' then
    v_dd := p_date_reference; v_df := p_date_reference;
  elsif p_periodicite = 'mensuel' then
    v_dd := date_trunc('month', p_date_reference)::date;
    v_df := (date_trunc('month', p_date_reference) + interval '1 month - 1 day')::date;
  else -- annuel
    v_dd := date_trunc('year', p_date_reference)::date;
    v_df := (date_trunc('year', p_date_reference) + interval '1 year - 1 day')::date;
  end if;

  -- Date d'arrêt du réalisé : min(fin de période, aujourd'hui). Futur → null.
  if current_date < v_dd then
    v_arrete := null;                 -- période future : réalisé nul
  elsif current_date >= v_df then
    v_arrete := v_df;                 -- période passée : période complète
  else
    v_arrete := current_date;         -- période en cours : arrêt aujourd'hui
  end if;

  v_libelle := (jsonb_build_object(
    'cible_montant_smart','Montant SMART','cible_montant_caisse','Montant caisse',
    'cible_commissions','Commissions','cible_comptes_dat','Comptes DAT',
    'cible_adhesions','Adhésions','cible_lyde_cash','Lydé Cash',
    'cible_reactivations_nb','Réactivations (nb)','cible_reactivations_montant','Réactivations (montant)',
    'cible_augmentations_nb','Augmentations de mise (nb)','cible_augmentations_montant','Augmentations de mise (montant)',
    'cible_assurances_nb','Assurances (nb)','cible_assurances_montant','Assurances (montant)',
    'cible_depot_dat','Dépôts DAT','cible_depot_dav','Dépôts DAV','cible_depot_pe','Dépôts PE'
  ) ->> p_mesure);

  -- ===============================================================
  -- Fonction interne inline via CTE : valeur de la mesure d'un objectif
  -- (SMART absorbe legacy cible_montant si cible_montant_smart NULL).
  -- Statut : 0→absent, 1→defini, 2+→conflit.
  -- Le match période dépend de p_periodicite (jour_date OU mois/annee OU annee).
  -- ===============================================================

  if p_niveau = 'agent' then
    with
    ags as (
      select a.id, a.nom, a.prenom, a.agence_id
      from public.agents a
      where a.role in ('agent','chef')
        and (v_agence_scope is null or a.agence_id = v_agence_scope)
        and (v_comptes='tous'
             or (v_comptes='actif'   and a.actif is true and coalesce(a.statut,'')='actif')
             or (v_comptes='inactif' and (a.actif is not true or coalesce(a.statut,'')<>'actif')))
    ),
    fids as (
      select fj.id, fj.agent_id, fj.observations, fj.commentaire_chef, fj.date,
             coalesce(fj.montant_smart,fj.montant_mobilise,0)  as smart,
             coalesce(fj.montant_caisse,fj.montant_rapporte,0) as caisse,
             coalesce(fj.montant_regularise,0)                 as regularise,
             public._fiche_manquant(fj)          as e_manquant,
             public._fiche_surplus(fj)           as e_surplus,
             public._fiche_manquant_restant(fj)  as e_manquant_restant,
             public._fiche_surplus_restant(fj)   as e_surplus_restant
      from public.fiches_journalieres fj
      join ags on ags.id = fj.agent_id
      where (v_arrete is not null and fj.date between v_dd and v_arrete)
        and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
    ),
    fic as (
      select f.agent_id,
        coalesce(sum(f.smart),0)  as total_smart,
        coalesce(sum(f.caisse),0) as total_caisse,
        coalesce(sum(f.e_manquant),0) as ecart_manquant,
        coalesce(sum(f.e_surplus),0)  as ecart_surplus,
        coalesce(sum(f.regularise),0) as regularise,
        coalesce(sum(f.e_manquant_restant),0) as manquant_restant,
        coalesce(sum(f.e_surplus_restant),0)  as surplus_restant,
        count(*) filter (where nullif(btrim(coalesce(f.observations,'')),'') is not null
                            or nullif(btrim(coalesce(f.commentaire_chef,'')),'') is not null) as nb_commentaires
      from fids f group by f.agent_id
    ),
    comm as (
      select distinct on (f.agent_id) f.agent_id,
        nullif(btrim(concat_ws(' — ',
          nullif(btrim(coalesce(f.observations,'')),''),
          nullif(btrim(coalesce(f.commentaire_chef,'')),''))),'') as texte,
        f.date as cdate, f.id as cfiche
      from fids f
      where nullif(btrim(coalesce(f.observations,'')),'') is not null
         or nullif(btrim(coalesce(f.commentaire_chef,'')),'') is not null
      order by f.agent_id, f.date desc, f.id
    ),
    react as (
      select fids.agent_id, count(*) filter (where r.reactif is true) as nb,
        coalesce(sum(r.montant_cotise) filter (where r.reactif is true),0) as montant
      from public.reactivations r join fids on fids.id=r.fiche_id group by fids.agent_id
    ),
    aug as (
      select fids.agent_id, count(*) as nb,
        coalesce(sum(greatest(coalesce(au.nouvelle_mise,0)-coalesce(au.ancienne_mise,0),0)),0) as montant
      from public.augmentations_mise au join fids on fids.id=au.fiche_id group by fids.agent_id
    ),
    assu as (
      select fids.agent_id, coalesce(sum(s.nb),0) as nb, coalesce(sum(s.montant),0) as montant
      from public.assurances_details s join fids on fids.id=s.fiche_id group by fids.agent_id
    ),
    -- objectif de l'agent pour la période exacte : compte + valeur si unique.
    obj as (
      select o.agent_id,
        count(*) as n,
        min(case when v_smart
                 then coalesce((to_jsonb(o)->>'cible_montant_smart')::numeric,(to_jsonb(o)->>'cible_montant')::numeric)
                 else (to_jsonb(o)->>p_mesure)::numeric end) as val_min,
        max(case when v_smart
                 then coalesce((to_jsonb(o)->>'cible_montant_smart')::numeric,(to_jsonb(o)->>'cible_montant')::numeric)
                 else (to_jsonb(o)->>p_mesure)::numeric end) as val_max
      from public.objectifs o
      where o.type_cible='agent'
        and o.type_periodicite=p_periodicite
        and coalesce(o.statut_objectif,'')='actif'
        and (case when v_smart then coalesce((to_jsonb(o)->>'cible_montant_smart'),(to_jsonb(o)->>'cible_montant'))
                  else (to_jsonb(o)->>p_mesure) end) is not null
        and (
             (p_periodicite='journalier' and o.jour_date = p_date_reference)
          or (p_periodicite='mensuel'    and o.mois = v_mois and o.annee = v_annee)
          or (p_periodicite='annuel'     and o.annee = v_annee)
        )
      group by o.agent_id
    ),
    calc as (
      select ags.id, ags.nom, ags.prenom, ags.agence_id, ag.nom as agence_nom,
        (case p_mesure
          when 'cible_montant_smart'         then coalesce(fic.total_smart,0)
          when 'cible_montant_caisse'        then coalesce(fic.total_caisse,0)
          when 'cible_commissions'           then coalesce((select sum(fj.commission_jour) from public.fiches_journalieres fj join fids on fids.id=fj.id where fids.agent_id=ags.id),0)
          when 'cible_comptes_dat'           then coalesce((select sum(coalesce(fj.comptes_ouverts_dat,fj.comptes_ouverts,0)) from public.fiches_journalieres fj join fids on fids.id=fj.id where fids.agent_id=ags.id),0)
          when 'cible_adhesions'             then coalesce((select sum(fj.nb_adhesions) from public.fiches_journalieres fj join fids on fids.id=fj.id where fids.agent_id=ags.id),0)
          when 'cible_lyde_cash'             then coalesce((select sum(fj.nb_abonnements_lyde_cash) from public.fiches_journalieres fj join fids on fids.id=fj.id where fids.agent_id=ags.id),0)
          when 'cible_depot_dat'             then coalesce((select sum(fj.montant_depot_dat) from public.fiches_journalieres fj join fids on fids.id=fj.id where fids.agent_id=ags.id),0)
          when 'cible_depot_dav'             then coalesce((select sum(fj.montant_depot_dav) from public.fiches_journalieres fj join fids on fids.id=fj.id where fids.agent_id=ags.id),0)
          when 'cible_depot_pe'              then coalesce((select sum(fj.montant_depot_pe) from public.fiches_journalieres fj join fids on fids.id=fj.id where fids.agent_id=ags.id),0)
          when 'cible_reactivations_nb'      then coalesce(react.nb,0)
          when 'cible_reactivations_montant' then coalesce(react.montant,0)
          when 'cible_augmentations_nb'      then coalesce(aug.nb,0)
          when 'cible_augmentations_montant' then coalesce(aug.montant,0)
          when 'cible_assurances_nb'         then coalesce(assu.nb,0)
          when 'cible_assurances_montant'    then coalesce(assu.montant,0)
        end)::numeric as realise,
        coalesce(obj.n,0) as n_obj,
        case when coalesce(obj.n,0)=1 then obj.val_min else null end as objectif,
        case when coalesce(obj.n,0)=0 then 'absent'
             when obj.n=1 then 'defini'
             else 'conflit' end as objectif_statut,
        coalesce(fic.ecart_manquant,0) as ecart_manquant,
        coalesce(fic.ecart_surplus,0)  as ecart_surplus,
        coalesce(fic.regularise,0)     as regularise,
        coalesce(fic.manquant_restant,0) as manquant_restant,
        coalesce(fic.surplus_restant,0)  as surplus_restant,
        coalesce(fic.nb_commentaires,0)  as nb_commentaires,
        comm.texte as dernier_commentaire, comm.cdate as dc_date, comm.cfiche as dc_fiche
      from ags
      left join public.agences ag on ag.id = ags.agence_id
      left join fic  on fic.agent_id  = ags.id
      left join comm on comm.agent_id = ags.id
      left join react on react.agent_id = ags.id
      left join aug  on aug.agent_id  = ags.id
      left join assu on assu.agent_id = ags.id
      left join obj  on obj.agent_id  = ags.id
    ),
    num as (
      select c.*, row_number() over (order by agence_nom nulls last, nom, prenom, id) as n
      from calc c
    )
    select coalesce(jsonb_agg(
      jsonb_build_object(
        'n', n, 'id', id, 'agence_id', agence_id,
        'agence_nom', coalesce(agence_nom,'(Sans agence)'),
        'agent_nom', btrim(coalesce(nom,'')||' '||coalesce(prenom,'')),
        'objectif', objectif, 'objectif_statut', objectif_statut,
        'realise', realise,
        'taux', case when objectif is null or objectif=0 then null else round(realise/objectif*100,2) end,
        'ecart', case when objectif is null then null else objectif - realise end
      )
      -- colonnes collecte : SMART uniquement
      || case when v_smart then jsonb_build_object(
           'ecart_caisse_manquant', ecart_manquant,
           'ecart_caisse_surplus', ecart_surplus,
           'regularise', regularise,
           'manquant_restant', manquant_restant,
           'surplus_restant', surplus_restant,
           'dernier_commentaire', dernier_commentaire,
           'dernier_commentaire_date', dc_date,
           'dernier_commentaire_fiche_id', dc_fiche
         ) else '{}'::jsonb end
      order by n), '[]'::jsonb)
    into v_lignes
    from num;

  else
    -- ===============================================================
    -- NIVEAU AGENCE ou GLOBAL. La cible est celle du NIVEAU (agence/global),
    -- PAS la somme des agents.
    -- CORRECTION (revue Codex) : on part des UNITÉS du périmètre (agences, ou
    -- une ligne société), pas des fiches. Une agence sans fiche reste présente
    -- (réalisé=0, objectif affiché). La ligne société existe toujours.
    -- Le réalisé est calculé par LEFT JOIN sur l'agrégat des fiches.
    -- ===============================================================
    with
    ags as (
      select a.id, a.agence_id
      from public.agents a
      where a.role in ('agent','chef')
        and (v_agence_scope is null or a.agence_id = v_agence_scope)
    ),
    fids as (
      select fj.id,
             a2.agence_id,
             coalesce(fj.montant_smart,fj.montant_mobilise,0)  as smart,
             coalesce(fj.montant_caisse,fj.montant_rapporte,0) as caisse
      from public.fiches_journalieres fj
      join ags on ags.id = fj.agent_id
      join public.agents a2 on a2.id = fj.agent_id
      where (v_arrete is not null and fj.date between v_dd and v_arrete)
        and coalesce(fj.statut_validation,'en_attente') = any(p_statuts)
    ),
    -- réalisé agrégé par agence (clé null = groupe « Sans agence »)
    real_par_agence as (
      select f.agence_id,
        (case p_mesure
          when 'cible_montant_smart'  then coalesce(sum(f.smart),0)
          when 'cible_montant_caisse' then coalesce(sum(f.caisse),0)
          when 'cible_commissions'    then coalesce((select sum(fj.commission_jour) from public.fiches_journalieres fj where fj.id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_comptes_dat'    then coalesce((select sum(coalesce(fj.comptes_ouverts_dat,fj.comptes_ouverts,0)) from public.fiches_journalieres fj where fj.id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_adhesions'      then coalesce((select sum(fj.nb_adhesions) from public.fiches_journalieres fj where fj.id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_lyde_cash'      then coalesce((select sum(fj.nb_abonnements_lyde_cash) from public.fiches_journalieres fj where fj.id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_depot_dat'      then coalesce((select sum(fj.montant_depot_dat) from public.fiches_journalieres fj where fj.id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_depot_dav'      then coalesce((select sum(fj.montant_depot_dav) from public.fiches_journalieres fj where fj.id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_depot_pe'       then coalesce((select sum(fj.montant_depot_pe) from public.fiches_journalieres fj where fj.id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_reactivations_nb'      then coalesce((select count(*) filter (where r.reactif is true) from public.reactivations r where r.fiche_id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_reactivations_montant' then coalesce((select sum(r.montant_cotise) filter (where r.reactif is true) from public.reactivations r where r.fiche_id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_augmentations_nb'      then coalesce((select count(*) from public.augmentations_mise au where au.fiche_id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_augmentations_montant' then coalesce((select sum(greatest(coalesce(au.nouvelle_mise,0)-coalesce(au.ancienne_mise,0),0)) from public.augmentations_mise au where au.fiche_id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_assurances_nb'         then coalesce((select sum(s.nb) from public.assurances_details s where s.fiche_id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
          when 'cible_assurances_montant'    then coalesce((select sum(s.montant) from public.assurances_details s where s.fiche_id in (select id from fids ff where ff.agence_id is not distinct from f.agence_id)),0)
        end)::numeric as realise
      from fids f
      group by f.agence_id
    ),
    -- UNITÉS de ligne :
    --   niveau agence  → toutes les agences du périmètre + groupe « Sans agence »
    --                    s'il existe des fiches sans agence.
    --   niveau global  → une seule unité « Société » (agence_id null, libellé fixe).
    unites as (
      select ag.id as agence_id, ag.nom as agence_nom
      from public.agences ag
      where p_niveau='agence' and (v_agence_scope is null or ag.id = v_agence_scope)
      union all
      select null::uuid, '(Sans agence)'
      where p_niveau='agence' and v_agence_scope is null
        and exists (select 1 from real_par_agence r where r.agence_id is null)
      union all
      select null::uuid, 'Société'
      where p_niveau='global'
    ),
    calc as (
      select
        u.agence_id, u.agence_nom,
        -- réalisé : agence → sa propre agrégation ; société → somme de tout
        case when p_niveau='global'
             then coalesce((select sum(r.realise) from real_par_agence r),0)
             else coalesce((select r.realise from real_par_agence r where r.agence_id is not distinct from u.agence_id),0)
        end as realise,
        ob.objectif, ob.objectif_statut
      from unites u
      left join lateral (
        select
          case when count(*)=1 then min(case when v_smart
                 then coalesce((to_jsonb(o)->>'cible_montant_smart')::numeric,(to_jsonb(o)->>'cible_montant')::numeric)
                 else (to_jsonb(o)->>p_mesure)::numeric end) else null end as objectif,
          case when count(*)=0 then 'absent' when count(*)=1 then 'defini' else 'conflit' end as objectif_statut
        from public.objectifs o
        where o.type_cible = (case when p_niveau='global' then 'global' else 'agence' end)
          and (p_niveau='global' or o.agence_id is not distinct from u.agence_id)
          and o.type_periodicite = p_periodicite
          and coalesce(o.statut_objectif,'')='actif'
          and (case when v_smart then coalesce((to_jsonb(o)->>'cible_montant_smart'),(to_jsonb(o)->>'cible_montant'))
                    else (to_jsonb(o)->>p_mesure) end) is not null
          and ( (p_periodicite='journalier' and o.jour_date = p_date_reference)
             or (p_periodicite='mensuel'    and o.mois = v_mois and o.annee = v_annee)
             or (p_periodicite='annuel'     and o.annee = v_annee) )
      ) ob on true
    ),
    num as (
      -- tri stable : société seule ; sinon par nom puis agence_id.
      select c.*, row_number() over (order by agence_nom nulls last, agence_id) as n
      from calc c
    )
    select coalesce(jsonb_agg(
      jsonb_build_object(
        'n', n, 'agence_id', agence_id, 'agence_nom', agence_nom,
        'objectif', objectif, 'objectif_statut', objectif_statut,
        'realise', realise,
        'taux', case when objectif is null or objectif=0 then null else round(realise/objectif*100,2) end,
        'ecart', case when objectif is null then null else objectif - realise end
      ) order by n), '[]'::jsonb)
    into v_lignes
    from num;

  end if;

  -- objectifs_incomplets : au moins une ligne absente ou en conflit.
  v_incomplets := exists (
    select 1 from jsonb_array_elements(v_lignes) l
    where (l->>'objectif_statut') in ('absent','conflit')
  );

  -- ===============================================================
  -- TOTAL : sommes serveur des lignes. Taux = Σréalisé / Σobjectif (jamais
  -- moyenne). Si une ligne du périmètre est absente/conflit → total signalé
  -- incomplet, taux & écart null (somme connue affichée quand même).
  -- ===============================================================
  select jsonb_build_object(
    'realise', coalesce((select sum((l->>'realise')::numeric) from jsonb_array_elements(v_lignes) l),0),
    'objectif', (select sum((l->>'objectif')::numeric) from jsonb_array_elements(v_lignes) l where (l->>'objectif') is not null),
    'objectifs_incomplets', v_incomplets
  ) into v_total;

  v_total := v_total || jsonb_build_object(
    'taux', case when v_incomplets or (v_total->>'objectif') is null or (v_total->>'objectif')::numeric = 0 then null
                 else round((v_total->>'realise')::numeric / (v_total->>'objectif')::numeric * 100, 2) end,
    'ecart', case when v_incomplets or (v_total->>'objectif') is null then null
                  else (v_total->>'objectif')::numeric - (v_total->>'realise')::numeric end
  );
  -- champs collecte au total : SMART/agent seulement
  if v_smart and p_niveau = 'agent' then
    v_total := v_total || jsonb_build_object(
      'ecart_caisse_manquant', coalesce((select sum((l->>'ecart_caisse_manquant')::numeric) from jsonb_array_elements(v_lignes) l),0),
      'ecart_caisse_surplus',  coalesce((select sum((l->>'ecart_caisse_surplus')::numeric) from jsonb_array_elements(v_lignes) l),0),
      'regularise',            coalesce((select sum((l->>'regularise')::numeric) from jsonb_array_elements(v_lignes) l),0),
      'manquant_restant',      coalesce((select sum((l->>'manquant_restant')::numeric) from jsonb_array_elements(v_lignes) l),0),
      'surplus_restant',       coalesce((select sum((l->>'surplus_restant')::numeric) from jsonb_array_elements(v_lignes) l),0)
    );
  end if;

  return jsonb_build_object(
    'ok', true,
    'meta', jsonb_build_object(
      'contrat_version', 2,
      'niveau', p_niveau, 'periodicite', p_periodicite,
      'mesure', p_mesure, 'libelle_mesure', v_libelle,
      'date_debut', v_dd, 'date_fin', v_df, 'date_arrete', v_arrete,
      'statuts', to_jsonb(p_statuts), 'comptes', v_comptes,
      'agence_id', v_agence_scope,
      'agence_nom', (select nom from public.agences where id = v_agence_scope),
      'objectifs_incomplets', v_incomplets,
      'smart', v_smart,
      'note', 'Période exacte, une cible, un taux. Absent/conflit → objectif null, taux null. Futur → réalisé nul. Aucune proratisation ni cumul.'
    ),
    'lignes', v_lignes,
    'total', v_total
  );
exception when others then
  return jsonb_build_object('ok', false, 'erreur', SQLERRM);
end;
$function$;

-- =====================================================================
-- Vérifications après exécution (lecture seule) — toutes attendues à 0 / égales :
--
-- 1) Montants stockés = ancien calcul (tant que le nouveau frontend n'est pas en ligne) :
-- select count(*) as ecarts_differents from public.fiches_journalieres
--  where montant_manquant <> greatest(coalesce(montant_smart,montant_mobilise,0)-coalesce(montant_caisse,montant_rapporte,0),0)
--     or montant_surplus  <> greatest(coalesce(montant_caisse,montant_rapporte,0)-coalesce(montant_smart,montant_mobilise,0),0);
--
-- 2) Régularisé par type cohérent avec le total :
-- select count(*) as regularise_incoherent from public.fiches_journalieres
--  where montant_regularise_manquant + montant_regularise_surplus <> coalesce(montant_regularise,0);
--
-- 3) Mêmes restants avant / après (fiches validées) :
-- select sum(case when e > 0 then greatest(e - coalesce(montant_regularise,0),0) else 0 end) as ancien_restant_manquant,
--        sum(greatest(montant_manquant - montant_regularise_manquant,0))                   as nouveau_restant_manquant,
--        sum(case when e < 0 then greatest(-e - coalesce(montant_regularise,0),0) else 0 end) as ancien_restant_surplus,
--        sum(greatest(montant_surplus - montant_regularise_surplus,0))                     as nouveau_restant_surplus
--   from (select f.*, coalesce(montant_smart,montant_mobilise,0)-coalesce(montant_caisse,montant_rapporte,0) as e
--           from public.fiches_journalieres f where statut_validation = 'validee') x;
-- =====================================================================
