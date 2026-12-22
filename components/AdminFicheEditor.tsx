'use client';

import { useEffect, useRef, useState } from 'react';
import { supabase } from '@/lib/supabase';
import { assertRpc } from '@/lib/agent-reporting';
import { networkButton as button, networkInput as input, networkPanel as panel } from './network-ui';
import { chargerZonesAgent, type ZoneOption } from '@/lib/zones-agent';

type Detail = Record<string, string | boolean>;
type Agent = { id: string; nom: string; prenom: string; role: string };
const empty = {
    date: new Date().toISOString().slice(0, 10), comptes_ouverts_dat: '', montant_smart: '', montant_caisse: '',
    montant_surplus: '', montant_manquant: '', nb_clients_sous_pret: '', nb_clients_sous_pret_parcourus: '',
    commission_jour: '', nb_clients_parcourus: '', nb_adhesions: '', nb_abonnements_lyde_cash: '',
    montant_depot_pe: '', montant_depot_dat: '', montant_depot_dav: '', observations: '', motif: '',
};
const number = (value: string) => Number(value || 0);

export default function AdminFicheEditor({ ficheId = null, onCancel, onSuccess }: {
    ficheId?: string | null;
    onCancel: () => void;
    onSuccess: () => void;
}) {
    const [form, setForm] = useState(empty), [agentId, setAgentId] = useState(''), [agents, setAgents] = useState<Agent[]>([]);
    const [reactivations, setReactivations] = useState<Detail[]>([]), [augmentations, setAugmentations] = useState<Detail[]>([]);
    const [assurances, setAssurances] = useState<Detail[]>([
        { type_assurance: 'Honaméto', nb: '', montant: '' }, { type_assurance: 'Akofa', nb: '', montant: '' },
    ]);
    const [busy, setBusy] = useState(false), [loading, setLoading] = useState(true), [error, setError] = useState('');
    // Fiche v2 : zone figée (zones du collaborateur choisi). zoneInitiale = undefined en création.
    const [zones, setZones] = useState<ZoneOption[]>([]), [zoneId, setZoneId] = useState('');
    const [zoneInitiale, setZoneInitiale] = useState<string | null | undefined>(undefined);
    const lock = useRef(false);
    useEffect(() => { let live = true; void (agentId ? chargerZonesAgent(agentId) : Promise.resolve([])).then(list => {
        if (!live) return;
        setZones(list);
        if (zoneInitiale === undefined) setZoneId(list.length === 1 ? list[0].id : '');
    }); return () => { live = false; }; }, [agentId, zoneInitiale]);
    useEffect(() => { let live = true; async function load() {
        setLoading(true); setError('');
        const people = await supabase.from('agents').select('id,nom,prenom,role').in('role', ['agent', 'chef']).eq('actif', true).eq('statut', 'actif').order('nom').order('prenom');
        if (!live) return;
        if (people.error) { setError('Collaborateurs indisponibles.'); setLoading(false); return; }
        setAgents((people.data || []) as Agent[]);
        if (!ficheId) { setLoading(false); return; }
        const result = await supabase.from('fiches_journalieres')
            .select('*,reactivations(*),augmentations_mise(*),assurances_details(*)').eq('id', ficheId).single();
        if (!live) return;
        if (result.error || !result.data) { setError('Fiche introuvable ou inaccessible.'); setLoading(false); return; }
        const f = result.data;
        setAgentId(String(f.agent_id || ''));
        setZoneInitiale(f.zone_id ?? null); setZoneId(f.zone_id ?? '');
        setForm({
            date: String(f.date || ''), comptes_ouverts_dat: String(f.comptes_ouverts_dat ?? f.comptes_ouverts ?? ''),
            montant_smart: String(f.montant_smart ?? f.montant_mobilise ?? ''), montant_caisse: String(f.montant_caisse ?? f.montant_rapporte ?? ''),
            montant_surplus: String(f.montant_surplus ?? ''), montant_manquant: String(f.montant_manquant ?? ''),
            nb_clients_sous_pret: String(f.nb_clients_sous_pret ?? ''),
            nb_clients_sous_pret_parcourus: String(f.nb_clients_sous_pret_parcourus ?? ''),
            commission_jour: String(f.commission_jour ?? ''), nb_clients_parcourus: String(f.nb_clients_parcourus ?? ''),
            nb_adhesions: String(f.nb_adhesions ?? ''), nb_abonnements_lyde_cash: String(f.nb_abonnements_lyde_cash ?? ''),
            montant_depot_pe: String(f.montant_depot_pe ?? ''), montant_depot_dat: String(f.montant_depot_dat ?? ''),
            montant_depot_dav: String(f.montant_depot_dav ?? ''), observations: String(f.observations || ''), motif: '',
        });
        setReactivations((f.reactivations || []).map((r: Record<string, unknown>) => ({ n_client: String(r.n_client || ''), nom_prenom: String(r.nom_prenom || ''), produit: String(r.produit || 'TONTINE'), mise: String(r.mise ?? ''), nouvelle_mise: String(r.nouvelle_mise ?? ''), montant_cotise: String(r.montant_cotise ?? ''), reactif: r.reactif !== false, commentaire: String(r.commentaire || '') })) as Detail[]);
        setAugmentations((f.augmentations_mise || []).map((r: Record<string, unknown>) => ({ nom_client: String(r.nom_client || ''), ancienne_mise: String(r.ancienne_mise ?? ''), nouvelle_mise: String(r.nouvelle_mise ?? ''), motif: String(r.motif || 'EPARGNE') })) as Detail[]);
        const current = f.assurances_details || [];
        setAssurances(['Honaméto', 'Akofa'].map(type => { const row = current.find((r: Record<string, unknown>) => r.type_assurance === type); return { type_assurance: type, nb: String(row?.nb ?? ''), montant: String(row?.montant ?? '') }; }));
        setLoading(false);
    } void load(); return () => { live = false; }; }, [ficheId]);

    const set = (key: keyof typeof empty, value: string) => setForm(current => ({ ...current, [key]: value }));
    const change = (setter: React.Dispatch<React.SetStateAction<Detail[]>>, index: number, key: string, value: string | boolean) => setter(rows => rows.map((row, i) => i === index ? { ...row, [key]: value } : row));
    async function submit(event: React.FormEvent) {
        event.preventDefault(); if (lock.current) return; lock.current = true; setBusy(true); setError('');
        try {
            // Écarts vides → le serveur les déduit de SMART − caisse ; zone envoyée en création ou si elle change.
            const optionnel = (key: 'montant_surplus' | 'montant_manquant') =>
                form[key].trim() === '' ? {} : { [key]: number(form[key]) };
            // Compteurs « sous prêt » : omis en création s'ils sont vides ; en édition, vide = effacer.
            const compteur = (key: 'nb_clients_sous_pret' | 'nb_clients_sous_pret_parcourus') =>
                form[key].trim() === '' && zoneInitiale === undefined ? {} : { [key]: form[key].trim() === '' ? null : number(form[key]) };
            if (form.nb_clients_sous_pret.trim() !== '' && form.nb_clients_sous_pret_parcourus.trim() !== ''
                && number(form.nb_clients_sous_pret_parcourus) > number(form.nb_clients_sous_pret)) {
                throw new Error('Les clients sous prêt parcourus ne peuvent pas dépasser le total des clients sous prêt.');
            }
            // Zone obligatoire pour toute nouvelle fiche ; une zone existante ne peut pas être retirée.
            if (zoneInitiale === undefined && !zoneId) throw new Error(zones.length ? 'Choisissez la zone de la fiche.' : 'Ce collaborateur n’a aucune zone : affectez-lui une zone avant de saisir une fiche.');
            if (zoneInitiale && !zoneId) throw new Error('La zone d’une fiche ne peut pas être retirée.');
            const zonePayload = zoneInitiale === undefined || zoneId !== (zoneInitiale ?? '') ? { zone_id: zoneId || null } : {};
            const payload = {
                date: form.date, ...zonePayload, ...optionnel('montant_surplus'), ...optionnel('montant_manquant'),
                ...compteur('nb_clients_sous_pret'), ...compteur('nb_clients_sous_pret_parcourus'), comptes_ouverts_dat: number(form.comptes_ouverts_dat), montant_smart: number(form.montant_smart),
                montant_caisse: number(form.montant_caisse), commission_jour: number(form.commission_jour),
                nb_clients_parcourus: number(form.nb_clients_parcourus), nb_adhesions: number(form.nb_adhesions),
                nb_abonnements_lyde_cash: number(form.nb_abonnements_lyde_cash), montant_depot_pe: number(form.montant_depot_pe),
                montant_depot_dat: number(form.montant_depot_dat), montant_depot_dav: number(form.montant_depot_dav),
                observations: form.observations.trim() || null,
            };
            const reactData = reactivations.filter(row => String(row.nom_prenom || '').trim()).map(row => ({ ...row, mise: number(String(row.mise || '')), nouvelle_mise: number(String(row.nouvelle_mise || '')), montant_cotise: number(String(row.montant_cotise || '')) }));
            const augData = augmentations.filter(row => String(row.nom_client || '').trim()).map(row => ({ ...row, ancienne_mise: number(String(row.ancienne_mise || '')), nouvelle_mise: number(String(row.nouvelle_mise || '')) }));
            const assurData = assurances.filter(row => number(String(row.nb || '')) > 0).map(row => ({ ...row, nb: number(String(row.nb || '')), montant: number(String(row.montant || '')) }));
            const result = await supabase.rpc('admin_enregistrer_fiche_complete', { p_agent_id: agentId, p_fiche: payload, p_reactivations: reactData, p_augmentations: augData, p_assurances: assurData, p_fiche_id: ficheId, p_motif: form.motif.trim() });
            assertRpc(result.data, result.error); onSuccess();
        } catch (reason) { setError(reason instanceof Error ? reason.message : 'Enregistrement refusé.'); }
        finally { lock.current = false; setBusy(false); }
    }
    const metric = (key: keyof typeof empty, label: string, type = 'number') => <label className="block text-sm">{label}<input type={type} min={type === 'number' ? 0 : undefined} step={type === 'number' ? 'any' : undefined} className={input} value={form[key]} onChange={event => set(key, event.target.value)}/></label>;
    if (loading) return <p role="status">Chargement de la fiche…</p>;
    return <form className="space-y-5" onSubmit={submit}><fieldset disabled={busy} className="space-y-5">
        {error && <p role="alert" className="rounded-xl bg-red-50 p-4 text-sm text-red-800">{error}</p>}
        <section className={panel + ' space-y-4'}><div><h3 className="font-bold">Collaborateur et journée</h3><p className="mt-1 text-xs text-slate-500">Le propriétaire d’une fiche existante ne peut pas être changé.</p></div><div className="grid gap-3 sm:grid-cols-2"><label className="block text-sm">Collaborateur<select required disabled={Boolean(ficheId)} className={input} value={agentId} onChange={event => setAgentId(event.target.value)}><option value="">Choisir…</option>{agents.map(agent => <option key={agent.id} value={agent.id}>{agent.prenom} {agent.nom} · {agent.role === 'chef' ? 'Chef' : 'Agent'}</option>)}</select></label>{metric('date', 'Date', 'date')}<label className="block text-sm sm:col-span-2">Zone<select className={input} value={zoneId} onChange={event => setZoneId(event.target.value)} disabled={!agentId}><option value="">{zoneInitiale === null ? 'Sans zone (fiche antérieure)' : zones.length === 0 ? 'Sans zone (aucune zone affectée)' : 'Sans zone'}</option>{zoneInitiale && !zones.some(zone => zone.id === zoneInitiale) && <option value={zoneInitiale}>Zone non affectée actuellement</option>}{zones.map(zone => <option key={zone.id} value={zone.id}>{zone.label}</option>)}</select>{zones.length > 1 && <span className="mt-1 block text-xs text-slate-500">Collaborateur multizone : une fiche par zone et par jour.</span>}</label></div></section>
        <section className={panel}><h3 className="mb-4 font-bold">Collecte et activité</h3><div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">{metric('montant_smart', 'Montant collecté')}{metric('montant_caisse', 'Montant caisse')}{metric('montant_surplus', 'Montant surplus')}{metric('montant_manquant', 'Manquant caisse')}{metric('commission_jour', 'Commission')}{metric('comptes_ouverts_dat', 'Nb comptes ouverts')}{metric('nb_clients_parcourus', 'Clients parcourus')}{metric('nb_adhesions', 'Adhésions')}{metric('nb_abonnements_lyde_cash', 'Abonnements Lyde Cash')}{metric('nb_clients_sous_pret', 'Total clients sous prêt')}{metric('nb_clients_sous_pret_parcourus', 'Clients sous prêt parcourus')}{metric('montant_depot_pe', 'Dépôts PE')}{metric('montant_depot_dat', 'Dépôts DAT')}{metric('montant_depot_dav', 'Dépôts DAV')}</div><p className="mt-3 text-xs text-slate-500">Surplus / manquant laissés vides : déduits de collecté − caisse.</p><label className="mt-4 block text-sm">Observations<textarea className={input + ' min-h-24'} value={form.observations} onChange={event => set('observations', event.target.value)}/></label></section>
        <Details title="Réactivations" rows={reactivations} setRows={setReactivations} add={() => setReactivations(rows => [...rows, { n_client: '', nom_prenom: '', produit: 'TONTINE', mise: '', nouvelle_mise: '', montant_cotise: '', reactif: true, commentaire: '' }])} fields={[['n_client', 'N° client'], ['nom_prenom', 'Nom et prénom'], ['produit', 'Produit'], ['mise', 'Mise'], ['nouvelle_mise', 'Nouvelle mise'], ['montant_cotise', 'Montant cotisé'], ['commentaire', 'Commentaire']]} change={change}/>
        <Details title="Augmentations de mise" rows={augmentations} setRows={setAugmentations} add={() => setAugmentations(rows => [...rows, { nom_client: '', ancienne_mise: '', nouvelle_mise: '', motif: 'EPARGNE' }])} fields={[['nom_client', 'Client'], ['ancienne_mise', 'Ancienne mise'], ['nouvelle_mise', 'Nouvelle mise'], ['motif', 'Motif']]} change={change}/>
        <section className={panel}><h3 className="mb-4 font-bold">Assurances</h3><div className="grid gap-3 sm:grid-cols-2">{assurances.map((row, index) => <article key={String(row.type_assurance)} className="rounded-xl border p-4"><strong>{String(row.type_assurance)}</strong><div className="mt-3 grid grid-cols-2 gap-3"><label className="text-sm">Nombre<input min="0" type="number" className={input} value={String(row.nb)} onChange={event => change(setAssurances, index, 'nb', event.target.value)}/></label><label className="text-sm">Montant<input min="0" step="any" type="number" className={input} value={String(row.montant)} onChange={event => change(setAssurances, index, 'montant', event.target.value)}/></label></div></article>)}</div></section>
        <section className={panel + ' space-y-3'}><label className="block text-sm">Motif administratif<textarea required minLength={5} className={input + ' min-h-24'} value={form.motif} onChange={event => set('motif', event.target.value)} placeholder="Expliquez pourquoi l’administration intervient sur cette fiche."/></label><div className="flex flex-wrap gap-2"><button className={button + ' !bg-blue-700 !text-white'} disabled={!agentId || form.motif.trim().length < 5}>{busy ? 'Enregistrement…' : ficheId ? 'Enregistrer et remettre en attente' : 'Créer la fiche'}</button><button type="button" className={button} onClick={onCancel}>Annuler</button></div></section>
    </fieldset></form>;
}

function Details({ title, rows, setRows, add, fields, change }: {
    title: string; rows: Detail[]; setRows: React.Dispatch<React.SetStateAction<Detail[]>>; add: () => void;
    fields: [string, string][]; change: (setter: React.Dispatch<React.SetStateAction<Detail[]>>, index: number, key: string, value: string | boolean) => void;
}) {
    return <section className={panel}><div className="mb-4 flex items-center justify-between gap-3"><h3 className="font-bold">{title}</h3><button type="button" className={button} onClick={add}>Ajouter</button></div>{rows.map((row, index) => <article key={index} className="mb-3 rounded-xl border p-4"><div className="grid gap-3 sm:grid-cols-2">{fields.map(([key, label]) => <label className="text-sm" key={key}>{label}<input className={input} type={['mise', 'nouvelle_mise', 'montant_cotise', 'ancienne_mise'].includes(key) ? 'number' : 'text'} min="0" step="any" value={String(row[key] ?? '')} onChange={event => change(setRows, index, key, event.target.value)}/></label>)}</div><button type="button" className={button + ' mt-3 text-red-700'} onClick={() => setRows(current => current.filter((_, i) => i !== index))}>Retirer cette ligne</button></article>)}{!rows.length && <p className="text-sm text-slate-500">Aucune ligne.</p>}</section>;
}
