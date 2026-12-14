'use client';
import { useEffect, useRef, useState, type ReactNode } from 'react';
import { getAccessTokenSafely, supabase } from '@/lib/supabase';
import { assertRpc, monthPeriod, validPeriod, type Period } from '@/lib/agent-reporting';
import { fetchAllRows } from '@/lib/supabase-pagination';
import { useTeamRpc } from '@/lib/use-team-rpc';
import { NetworkRecords, NetworkState, NetworkTabs } from './NetworkWorkspace';
import { emptyNetworkFilters, NO_ATTACHMENT, type NetworkFilters } from '@/lib/network-reporting';
import { networkButton as button, networkInput as input, networkPanel as panel, type Directory } from './network-ui';
import AdminFicheEditor from './AdminFicheEditor';
type Row = Record<string, unknown>;
type Result = {
    ok: true;
    total_filtre: number;
    [key: string]: unknown;
};
const text = (r: Row, k: string) => String(r[k] ?? '');
const labels: Record<string, string> = { nom: 'Nom', prenom: 'Prénom', email: 'Email', telephone: 'Téléphone', role: 'Rôle', agence_nom: 'Agence', equipe_nom: 'Équipe', statut: 'Statut', etat_compte: 'État du compte', archive_at: 'Archivé le', archive_motif: 'Motif d’archivage', auth_archivage_etat: 'État Auth', auth_archivage_erreur: 'Incident Auth', nb_equipes: 'Équipes', nb_membres: 'Membres', nb_chefs: 'Chefs', nb_zones: 'Zones', chef_nom: 'Référent', numero: 'Numéro', nb_agents: 'Agents', date_op: 'Date', operation: 'Opération', acteur_email: 'Auteur', cible_type: 'Type de cible', actif: 'Actif', region: 'Région', ville: 'Ville', description: 'Description', adresse: 'Adresse', ancienne_valeur: 'Avant', nouvelle_valeur: 'Après', motif: 'Motif' };
const anomalies: Record<string, string> = { agents_sans_agence: 'Collecteurs sans agence', agents_sans_equipe: 'Collecteurs sans équipe', equipes_sans_referent: 'Équipes sans référent', equipes_sans_membre: 'Équipes sans membre', chefs_sans_equipe: 'Chefs sans équipe', zones_orphelines: 'Zones sans agence', membres_role_gestion_en_equipe: 'Rôles de gestion rattachés à une équipe' };
const tabs = [['summary', 'Synthèse'], ['fiches', 'Fiches'], ['utilisateurs', 'Utilisateurs'], ['agences', 'Agences'], ['equipes', 'Équipes'], ['zones', 'Zones'], ['journal', 'Journal'], ['permissions', 'Droits']] as const;
const columns: Record<string, string[]> = { utilisateurs: ['prenom', 'nom', 'role', 'agence_nom', 'equipe_nom', 'etat_compte'], agences: ['nom', 'ville', 'actif', 'nb_equipes', 'nb_membres', 'nb_zones'], equipes: ['nom', 'agence_nom', 'actif', 'chef_nom', 'nb_chefs', 'nb_membres', 'nb_zones'], zones: ['numero', 'nom', 'agence_nom', 'actif', 'nb_agents', 'nb_equipes'], journal: ['date_op', 'operation', 'acteur_email', 'cible_type'], anomalies: ['nom', 'prenom', 'role', 'agence_nom', 'equipe_nom'] };
const display = (value: unknown): string => value === null || value === undefined ? '—' : typeof value === 'boolean' ? value ? 'Oui' : 'Non' : typeof value === 'object' ? JSON.stringify(value) : String(value);
export default function AdminWorkspace({ selfId, directory, onChange }: {
    selfId: string;
    directory: Directory;
    onChange: () => void;
}) {
    const [tab, setTab] = useState('summary'), [query, setQuery] = useState(''), [role, setRole] = useState(''), [agency, setAgency] = useState(''), [team, setTeam] = useState(''), [state, setState] = useState(''), [page, setPage] = useState(1), [anomaly, setAnomaly] = useState(''), [operation, setOperation] = useState(''), [actor, setActor] = useState(''), [kind, setKind] = useState(''), [start, setStart] = useState(''), [end, setEnd] = useState(''), [selected, setSelected] = useState<Row | null>(null), [creating, setCreating] = useState(false);
    const summary = useTeamRpc<{
        ok: true;
        totaux: Record<string, number>;
        anomalies: Record<string, number>;
        effectifs_par_role: Row[];
    }>('admin_synthese', {}, tab === 'summary');
    const name = tab === 'journal' ? 'admin_journal' : tab === 'anomalies' ? 'admin_anomalies_rattachement' : `admin_annuaire_${tab}`;
    const args = { p_page: page, p_taille: 20, ...(tab === 'utilisateurs' ? { p_role: role || null, p_agence_id: agency || null, p_equipe_id: team || null, p_etat: state || null, p_recherche: query || null } : tab === 'agences' ? { p_actif: state ? state === 'actif' : null, p_recherche: query || null } : tab === 'equipes' ? { p_agence_id: agency || null, p_recherche: query || null } : tab === 'zones' ? { p_agence_id: agency || null } : tab === 'anomalies' ? { p_type: anomaly } : tab === 'journal' ? { p_operation: operation || null, p_acteur_id: actor || null, p_cible_type: kind || null, p_date_debut: start || null, p_date_fin: end || null } : {}) };
    const validDates = !start || !end || start <= end;
    const rpc = useTeamRpc<Result>(name, args, !['summary', 'fiches', 'permissions'].includes(tab) && validDates);
    const dataKey = tab === 'journal' ? 'evenements' : tab === 'anomalies' ? 'elements' : tab;
    const rows = (rpc.data?.[dataKey] || []) as Row[];
    const changeTab = (value: string) => { setTab(value); setPage(1); setQuery(''); setState(''); setSelected(null); setCreating(false); };
    const changed = () => { void rpc.refresh(); void summary.refresh(); onChange(); };
    const selectFilter = (setter: (v: string) => void, v: string) => { setter(v); setPage(1); };
    return <div className="space-y-5"><NetworkTabs label="Administration" items={tabs.map(([a, b]) => [a, b])} value={tab} onChange={changeTab}/>
 {tab === 'summary' ? <><NetworkState {...summary}/>{summary.data && <><div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">{[['nb_agents_collecte', 'Agents et chefs'], ['nb_actifs', 'Comptes actifs'], ['nb_agences_actives', 'Agences actives'], ['nb_equipes', 'Équipes']].map(([k, label]) => <article className={panel} key={k}><p className="text-sm text-slate-500">{label}</p><strong className="mt-3 block text-3xl">{summary.data!.totaux[k]}</strong></article>)}</div><section className={panel}><h2 className="text-lg font-bold">Qualité des rattachements</h2><p className="my-2 text-sm text-slate-500">Ouvrez une anomalie pour retrouver les comptes ou structures concernés.</p><div className="grid gap-3 md:grid-cols-2">{Object.entries(anomalies).map(([key, label]) => <button key={key} className="flex justify-between rounded-xl border p-4 text-left hover:bg-blue-50" onClick={() => { setAnomaly(key); changeTab('anomalies'); }}><span>{label}</span><strong className={summary.data!.anomalies[key] ? 'text-amber-700' : 'text-emerald-700'}>{summary.data!.anomalies[key] ?? 0}</strong></button>)}</div></section><section className={panel}><h2 className="mb-4 font-bold">Effectifs par rôle</h2><div className="grid gap-3 md:grid-cols-5">{summary.data.effectifs_par_role.map(r => <div key={text(r, 'role')} className="rounded-xl bg-slate-50 p-4"><strong>{text(r, 'role')}</strong><p className="text-sm">{text(r, 'actifs')} actifs</p><p className="text-xs text-slate-500">{text(r, 'non_actifs')} non actifs · {text(r, 'total')} au total</p></div>)}</div></section></>}</> : tab === 'fiches' ? <AdminRecords directory={directory}/> : tab === 'permissions' ? <section className={panel}><h2 className="text-xl font-bold">Droits fixes par rôle</h2><p className="my-3 text-sm text-slate-500">Les autorisations sont contrôlées côté serveur. Cette page présente les périmètres métier ; aucune case ne modifie les droits.</p>{[['Agent', 'Ses fiches, rapports, objectifs et performances.'], ['Chef', 'Ses données individuelles et celles de son équipe ; plusieurs chefs sont possibles. Le référent n’est pas le seul chef autorisé.'], ['Responsable d’agence', 'Son agence, ses équipes et collaborateurs ; objectifs individuels et d’équipe.'], ['Direction générale', 'Pilotage de tout le réseau ; objectifs agence et réseau.'], ['Admin', 'Pilotage réseau, administration et actions métier autorisées. Les contrôles de validation et de régularisation restent applicables.']].map(([r, d]) => <article key={r} className="border-t py-4"><strong>{r}</strong><p className="mt-1 text-sm text-slate-500">{d}</p></article>)}</section> : <section className={panel}>
 <div className="mb-5 flex flex-wrap items-center justify-between gap-3"><h2 className="text-xl font-bold">{tab === 'anomalies' ? anomalies[anomaly] : tabs.find(t => t[0] === tab)?.[1]}</h2><div className="flex gap-2"><button className={button} onClick={() => void rpc.refresh()}>Actualiser</button>{['utilisateurs', 'agences', 'equipes', 'zones'].includes(tab) && <button className={button + ' !bg-blue-700 !text-white'} onClick={() => setCreating(true)}>Créer</button>}</div></div>
 <div className="mb-5 grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
 {['utilisateurs', 'agences', 'equipes'].includes(tab) && <label className="text-xs">Recherche<input className={input} value={query} placeholder="Nom, identité…" onChange={e => selectFilter(setQuery, e.target.value)}/></label>}
 {['utilisateurs', 'equipes', 'zones'].includes(tab) && <label className="text-xs">Agence<select className={input} value={agency} onChange={e => { selectFilter(setAgency, e.target.value); setTeam(''); }}><option value="">Toutes</option><option value="00000000-0000-0000-0000-000000000000">Sans agence</option>{directory.agencies.map(a => <option key={a.id} value={a.id}>{a.nom}</option>)}</select></label>}
 {tab === 'utilisateurs' && <><label className="text-xs">Rôle<select className={input} value={role} onChange={e => selectFilter(setRole, e.target.value)}><option value="">Tous</option>{['agent', 'chef', 'responsable', 'dg', 'admin'].map(r => <option key={r}>{r}</option>)}</select></label><label className="text-xs">Équipe<select className={input} value={team} onChange={e => selectFilter(setTeam, e.target.value)}><option value="">Toutes</option><option value="00000000-0000-0000-0000-000000000000">Sans équipe</option>{directory.teams.filter(t => !agency || t.agence_id === agency).map(t => <option key={t.id} value={t.id}>{t.nom}</option>)}</select></label></>}
 {['utilisateurs', 'agences'].includes(tab) && <label className="text-xs">État<select className={input} value={state} onChange={e => selectFilter(setState, e.target.value)}><option value="">Tous</option><option value="actif">Actifs</option><option value="suspendu">Suspendus</option>{tab === 'utilisateurs' && <option value="archive">Archivés</option>}</select></label>}
 {tab === 'journal' && <><label className="text-xs">Opération<select className={input} value={operation} onChange={e => selectFilter(setOperation, e.target.value)}><option value="">Toutes</option>{['muter_role', 'archiver_agent', 'creer_agence', 'editer_agence', 'creer_equipe', 'editer_equipe', 'creer_zone', 'editer_zone', 'definir_chef', 'retirer_chef', 'muter_membre_equipe', 'editer_agent', 'toggle_agent_statut', 'toggle_agence', 'toggle_equipe', 'toggle_zone', 'supprimer_equipe', 'gerer_zones_agent', 'gerer_zones_equipe'].map(o => <option key={o}>{o}</option>)}</select></label><label className="text-xs">Type de cible<select className={input} value={kind} onChange={e => selectFilter(setKind, e.target.value)}><option value="">Tous</option>{['agent', 'equipe', 'agence', 'zone'].map(k => <option key={k}>{k}</option>)}</select></label><label className="text-xs">Auteur (identifiant)<input className={input} value={actor} onChange={e => selectFilter(setActor, e.target.value)}/></label><label className="text-xs">Du<input type="date" className={input} value={start} onChange={e => selectFilter(setStart, e.target.value)}/></label><label className="text-xs">Au<input type="date" className={input} value={end} onChange={e => selectFilter(setEnd, e.target.value)}/></label></>}
 </div>{!validDates && <p role="alert">La fin doit suivre le début.</p>}<NetworkState {...rpc}/>{rpc.data && <><div className="overflow-x-auto"><table className="w-full text-left text-sm"><thead><tr>{columns[tab].map(k => <th className="border-b p-3 text-xs text-slate-500" key={k}>{labels[k] || k}</th>)}<th className="border-b p-3">Détail</th></tr></thead><tbody>{rows.map((r, i) => <tr className="border-b hover:bg-slate-50" key={text(r, 'id') || text(r, 'agent_id') || text(r, 'equipe_id') || text(r, 'zone_id') || i}>{columns[tab].map(k => <td className="p-3" key={k}>{display(r[k])}</td>)}<td className="p-3"><button className={button} onClick={() => setSelected(r)}>Ouvrir</button></td></tr>)}</tbody></table></div>{!rows.length && <p className="py-8 text-center text-slate-500">Aucun résultat pour ces filtres.</p>}<div className="mt-5 flex items-center justify-between gap-3 text-sm"><span>{rpc.data.total_filtre} résultat(s) · Page {page}</span><div className="flex gap-2"><button className={button} disabled={page === 1} onClick={() => setPage(page - 1)}>Précédent</button><button className={button} disabled={page * 20 >= rpc.data.total_filtre} onClick={() => setPage(page + 1)}>Suivant</button></div></div></>}
 </section>}
 {selected && <AdminDetail key={text(selected, 'id') || JSON.stringify(selected)} row={selected} kind={tab === 'anomalies' ? (selected.agent_id ? 'utilisateurs' : selected.equipe_id ? 'equipes' : 'zones') : tab} selfId={selfId} directory={directory} close={() => setSelected(null)} done={() => { setSelected(null); changed(); }}/>}
 {creating && <CreateEntity kind={tab} directory={directory} close={() => setCreating(false)} done={() => { setCreating(false); changed(); }}/>}</div>;
}
function AdminRecords({ directory }: { directory: Directory }) {
    const [filters, setFilters] = useState<NetworkFilters>(emptyNetworkFilters);
    const [period, setPeriod] = useState<Period>(monthPeriod);
    const [creating, setCreating] = useState(false), [version, setVersion] = useState(0);
    const teams = directory.teams.filter(team => !filters.agenceId || (filters.agenceId === NO_ATTACHMENT ? team.agence_id === null : team.agence_id === filters.agenceId));
    const members = directory.members.filter(member => (!filters.agenceId || (filters.agenceId === NO_ATTACHMENT ? member.agence_id === null : member.agence_id === filters.agenceId)) && (!filters.equipeId || (filters.equipeId === NO_ATTACHMENT ? member.equipe_id === null : member.equipe_id === filters.equipeId)));
    const recordsKey = JSON.stringify({ filters, period, version });
    return <div className="space-y-5">
 <section className="overflow-hidden rounded-3xl border border-blue-100 bg-gradient-to-br from-slate-950 via-blue-950 to-blue-800 p-6 text-white shadow-lg shadow-blue-950/10">
  <div className="flex flex-wrap items-start justify-between gap-5"><div className="max-w-3xl"><p className="text-xs font-bold uppercase tracking-[.22em] text-blue-200">Administration des fiches</p><h2 className="mt-3 text-2xl font-bold sm:text-3xl">Contrôler chaque journée depuis un espace unique</h2><p className="mt-3 text-sm leading-6 text-blue-100">Consultez les fiches du réseau, exportez leur détail, validez-les, corrigez-les ou annulez-les sans perdre l’historique.</p></div><div className="flex flex-col items-end gap-3"><span className="rounded-full border border-white/20 bg-white/10 px-4 py-2 text-xs font-semibold">Actions tracées par le backend</span><button className={button + ' !border-white/30 !bg-white !text-blue-900'} onClick={() => setCreating(true)}>Créer une fiche</button></div></div>
 </section>
 <section className={panel} aria-label="Filtres des fiches administratives">
  <div className="mb-5 flex flex-wrap items-start justify-between gap-3"><div><h3 className="text-lg font-bold">Périmètre de consultation</h3><p className="mt-1 text-sm text-slate-500">Affinez par période, agence, équipe ou collaborateur.</p></div><button className={button} onClick={() => { setFilters(emptyNetworkFilters); setPeriod(monthPeriod()); }}>Réinitialiser</button></div>
  <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-5">
   <label className="text-sm font-medium text-slate-600">Du<input aria-label="Début de période des fiches" type="date" className={input + ' mt-1'} value={period.debut} onChange={event => setPeriod({ ...period, debut: event.target.value })}/></label>
   <label className="text-sm font-medium text-slate-600">Au<input aria-label="Fin de période des fiches" type="date" className={input + ' mt-1'} value={period.fin} onChange={event => setPeriod({ ...period, fin: event.target.value })}/></label>
   <label className="text-sm font-medium text-slate-600">Agence<select aria-label="Agence des fiches" className={input + ' mt-1'} value={filters.agenceId || ''} onChange={event => setFilters({ ...filters, agenceId: event.target.value || null, equipeId: null, membreId: null })}><option value="">Toutes les agences</option><option value={NO_ATTACHMENT}>Sans agence</option>{directory.agencies.map(agency => <option key={agency.id} value={agency.id}>{agency.nom}{agency.actif ? '' : ' · inactive'}</option>)}</select></label>
   <label className="text-sm font-medium text-slate-600">Équipe<select aria-label="Équipe des fiches" className={input + ' mt-1'} value={filters.equipeId || ''} onChange={event => setFilters({ ...filters, equipeId: event.target.value || null, membreId: null })}><option value="">Toutes les équipes</option><option value={NO_ATTACHMENT}>Sans équipe</option>{teams.map(team => <option key={team.id} value={team.id}>{team.nom}</option>)}</select></label>
   <label className="text-sm font-medium text-slate-600">Collaborateur<select aria-label="Collaborateur des fiches" className={input + ' mt-1'} value={filters.membreId || ''} onChange={event => setFilters({ ...filters, membreId: event.target.value || null })}><option value="">Tous les collaborateurs</option>{members.map(member => <option key={member.id} value={member.id}>{member.prenom} {member.nom}{member.role === 'chef' ? ' · Chef' : ''}</option>)}</select></label>
  </div>
 </section>
 {!validPeriod(period) ? <p role="alert" className="rounded-2xl border border-red-200 bg-red-50 p-4 text-sm font-medium text-red-800">Choisissez une période valide : la date de fin doit suivre la date de début.</p> : <NetworkRecords key={recordsKey} filters={filters} period={period} gaps={false} admin/>}
 <section className="rounded-2xl border border-blue-100 bg-blue-50 p-5 text-blue-950"><h3 className="font-bold">Historique préservé</h3><p className="mt-2 text-sm leading-6">Une fiche en attente peut être corrigée. Une fiche validée ou régularisée passe par une annulation tracée ; les régularisations sont contrepassées et conservées.</p></section>
 {creating && <Drawer title="Créer une fiche pour un collaborateur" close={() => setCreating(false)}><AdminFicheEditor onCancel={() => setCreating(false)} onSuccess={() => { setCreating(false); setVersion(value => value + 1); }}/></Drawer>}
 </div>;
}
function Drawer({ title, close, children, busy = false }: {
    title: string;
    close: () => void;
    children: ReactNode;
    busy?: boolean;
}) {
    const ref = useRef<HTMLDialogElement>(null);
    useEffect(() => { const trigger = document.activeElement as HTMLElement | null; const d = ref.current; d?.showModal(); return () => { d?.close(); trigger?.focus(); }; }, []);
    return <dialog ref={ref} aria-label={title} onCancel={e => { e.preventDefault(); if (!busy)
        close(); }} className="fixed inset-y-0 left-auto right-0 m-0 h-dvh max-h-none w-full max-w-none overflow-y-auto bg-slate-50 p-0 text-slate-900 backdrop:bg-slate-950/50 sm:w-[min(740px,90vw)]"><header className="sticky top-0 z-10 flex items-center justify-between gap-4 border-b bg-white p-5"><h2 className="text-xl font-bold">{title}</h2><button disabled={busy} className={button} onClick={close}>Fermer</button></header><div className="space-y-5 p-5">{children}</div></dialog>;
}
async function requestAdmin(path: string, body: Row) {
    const accessToken = await getAccessTokenSafely();
    if (!accessToken)
        throw new Error('Session expirée.');
    const r = await fetch('/api/admin/' + path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ ...body, callerToken: accessToken }) });
    const result = await r.json();
    if (!r.ok || result.ok !== true)
        throw new Error(result.error || 'Opération refusée.');
}
function password() { const bytes = crypto.getRandomValues(new Uint8Array(20)); return Array.from(bytes, b => 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#'[b % 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789!@#'.length]).join(''); }
function AdminDetail({ row, kind, selfId, directory, close, done }: {
    row: Row;
    kind: string;
    selfId: string;
    directory: Directory;
    close: () => void;
    done: () => void;
}) {
    const id = text(row, 'id') || text(row, 'agent_id') || text(row, 'equipe_id') || text(row, 'zone_id');
    const [form, setForm] = useState({ nom: text(row, 'nom'), prenom: text(row, 'prenom'), telephone: text(row, 'telephone') }), [assignment, setAssignment] = useState({ role: text(row, 'role'), agenceId: text(row, 'agence_id'), equipeId: text(row, 'equipe_id'), motif: '' }), [busy, setBusy] = useState(false), [error, setError] = useState(''), [notice, setNotice] = useState(''), [secret, setSecret] = useState(''), [archiveMotif, setArchiveMotif] = useState(text(row, 'archive_motif')), [zones, setZones] = useState<string[]>([]), [choices, setChoices] = useState<Row[]>([]), [zonesReady, setZonesReady] = useState(false), [detailTab, setDetailTab] = useState('identity');
    const lock = useRef(false);
    useEffect(() => { let live = true; if (!['utilisateurs', 'equipes'].includes(kind))
        return; async function load() { const field = kind === 'utilisateurs' ? 'agent_id' : 'equipe_id'; const [links, available] = await Promise.all([fetchAllRows<Row>((a, b) => supabase.from(kind === 'utilisateurs' ? 'agent_zones' : 'equipe_zones').select('zone_id').eq(field, id).order('zone_id').range(a, b)), fetchAllRows<Row>((a, b) => supabase.from('zones').select('id,nom,numero,actif').eq('agence_id', text(row, 'agence_id')).eq('actif', true).order('id').range(a, b))]); if (!live)
        return; if (links.error || available.error) {
        setError('Zones indisponibles. Fermez et réessayez.');
        return;
    } setZones((links.data || []).map(r => text(r, 'zone_id'))); setChoices(available.data || []); setZonesReady(true); } void load(); return () => { live = false; }; }, [id, kind, row]);
    async function action(run: () => Promise<unknown>, message: string, refresh = true) { if (lock.current)
        return; lock.current = true; setBusy(true); setError(''); setNotice(''); try {
        await run();
        if (refresh)
            done();
        else
            setNotice(message);
    }
    catch (e) {
        setError(e instanceof Error ? e.message : 'Opération impossible.');
    }
    finally {
        lock.current = false;
        setBusy(false);
    } }
    const mutate = (name: string, args: Row) => action(async () => { const r = await supabase.rpc(name, args); assertRpc(r.data, r.error); }, 'Enregistré.');
    const isUser = kind === 'utilisateurs', collector = ['agent', 'chef'].includes(text(row, 'role')), archived = Boolean(row.archive_at);
    const userTabs: [string, string][] = [['identity', 'Identité'], ['access', 'Accès'], ['assignment', 'Rôle et rattachement'], ...(collector ? [['zones', 'Zones'] as [string, string]] : [])];
    const assignmentAgencies = directory.agencies.filter(a => a.actif || a.id === text(row, 'agence_id'));
    const assignmentTeams = directory.teams.filter(t => (!assignment.agenceId || t.agence_id === assignment.agenceId) && (t.actif || t.id === text(row, 'equipe_id')));
    const assignmentNeedsAgency = ['agent', 'chef', 'responsable'].includes(assignment.role);
    const assignmentNeedsTeam = assignment.role === 'chef';
    const assignmentChanged = assignment.role !== text(row, 'role') || assignment.agenceId !== text(row, 'agence_id') || assignment.equipeId !== text(row, 'equipe_id');
    return <Drawer title={kind === 'journal' ? 'Événement administratif' : `${text(row, 'prenom')} ${text(row, 'nom')}`.trim() || 'Détail'} close={close} busy={busy}><section className={panel}><dl className="grid gap-3 sm:grid-cols-2">{Object.entries(row).filter(([k]) => k !== 'id' && !k.endsWith('_id') && (kind === 'journal' || ['prenom', 'nom', 'role', 'statut', 'etat_compte', 'actif', 'agence_nom', 'equipe_nom', 'chef_nom', 'nb_chefs', 'nb_membres', 'nb_zones', 'numero', 'email', 'telephone', 'archive_at', 'archive_motif', 'auth_archivage_etat', 'auth_archivage_erreur'].includes(k))).map(([k, v]) => <div key={k}><dt className="text-xs text-slate-500">{labels[k] || k}</dt><dd className="break-words text-sm">{display(v)}</dd></div>)}</dl></section>{error && <p role="alert" className="rounded-xl bg-red-50 p-4 text-red-800">{error}</p>}{notice && <p role="status">{notice}</p>}
 {isUser && <><NetworkTabs label="Rubriques utilisateur" items={userTabs} value={detailTab} onChange={setDetailTab}/><form className={panel + ' space-y-3 ' + (detailTab === 'identity' ? '' : 'hidden')} onSubmit={e => { e.preventDefault(); void mutate('admin_editer_agent', { p_agent_id: id, p_nom: form.nom.trim(), p_prenom: form.prenom.trim(), p_telephone: form.telephone.trim() }); }}><h3 className="font-bold">Identité</h3>{(['nom', 'prenom', 'telephone'] as const).map(k => <label className="block text-sm" key={k}>{labels[k]}<input required={k !== 'telephone'} disabled={busy} className={input} value={form[k]} onChange={e => setForm({ ...form, [k]: e.target.value })}/></label>)}<p className="text-xs text-slate-500">L’email de connexion n’est pas modifié par ce formulaire.</p><button disabled={busy} className={button}>Enregistrer l’identité</button></form><section className={panel + ' space-y-4 ' + (detailTab === 'access' ? '' : 'hidden')}><div><h3 className="font-bold">Accès au compte</h3><p className="mt-1 text-xs leading-5 text-slate-500">La suspension reste réversible. L’archivage retire définitivement l’accès Auth tout en conservant les fiches et l’audit PERCOM.</p></div>{archived ? <div className="rounded-2xl border border-slate-200 bg-slate-50 p-4"><p className="font-semibold text-slate-800">Compte archivé</p><p className="mt-1 text-sm text-slate-600">Cet accès ne peut pas être réactivé. Le profil métier reste disponible pour les historiques.</p>{row.auth_archivage_etat !== 'termine' && <button className={button + ' mt-3 !bg-amber-700 !text-white'} disabled={busy || archiveMotif.trim().length < 5} onClick={() => void action(() => requestAdmin('archive-user', { agentId: id, motif: archiveMotif }), 'Archivage Auth repris.')}>Reprendre l’archivage Auth</button>}</div> : <><button disabled={busy || selfId === id} className={button} onClick={() => { if (window.confirm('Confirmer le changement de statut de ce compte ?')) void mutate('admin_toggle_agent_statut', { p_agent_id: id, p_actif: !(row.actif === true && row.statut === 'actif') }); }}>{row.actif === true && row.statut === 'actif' ? 'Suspendre' : 'Activer'}</button>{selfId === id && <p className="text-xs text-slate-500">Vous ne pouvez pas modifier votre propre statut.</p>}{row.role !== 'admin' && <><label className="block text-sm">Nouveau mot de passe<input autoComplete="new-password" type="text" className={input} value={secret} onChange={e => setSecret(e.target.value)}/></label><div className="flex flex-wrap gap-2"><button className={button} disabled={busy} onClick={() => setSecret(password())}>Générer</button><button className={button} disabled={busy || secret.length < 8} onClick={() => { if (window.confirm('Réinitialiser le mot de passe de ce compte ?')) void action(() => requestAdmin('reset-password', { agentId: id, newPassword: secret }), 'Mot de passe modifié. Transmettez-le par un canal sécurisé.', false); }}>Réinitialiser</button></div></>}<div className="rounded-2xl border border-red-200 bg-red-50 p-4 text-red-950"><h4 className="font-bold">Archiver définitivement le compte</h4><p className="mt-1 text-xs leading-5">Le compte Auth sera supprimé de façon douce et ne pourra plus être utilisé. Les données métier restent conservées.</p><label className="mt-3 block text-sm">Motif<textarea required minLength={5} disabled={busy || selfId === id} className={input + ' min-h-20 bg-white'} value={archiveMotif} onChange={e => setArchiveMotif(e.target.value)} placeholder="Ex. départ définitif du collaborateur…"/></label><button className={button + ' mt-3 !border-red-700 !bg-red-700 !text-white'} disabled={busy || selfId === id || archiveMotif.trim().length < 5} onClick={() => { if (window.confirm('Archiver définitivement ce compte ? Cette action supprime son accès Auth et ne peut pas être annulée.')) void action(() => requestAdmin('archive-user', { agentId: id, motif: archiveMotif.trim() }), 'Compte archivé.'); }}>Archiver le compte</button></div></>}</section><form className={panel + ' space-y-4 ' + (detailTab === 'assignment' ? '' : 'hidden')} onSubmit={e => { e.preventDefault(); const resume = `${text(row, 'role')} → ${assignment.role}`; if (window.confirm(`Confirmer le changement ${resume} ? Les zones et objectifs automatiques seront ajustés au nouveau périmètre.`)) void mutate('admin_muter_role', { p_agent_id: id, p_nouveau_role: assignment.role, p_agence_id: assignmentNeedsAgency ? assignment.agenceId || null : null, p_equipe_id: ['agent', 'chef'].includes(assignment.role) ? assignment.equipeId || null : null, p_motif: assignment.motif.trim() }); }}><div><h3 className="font-bold">Rôle et rattachement</h3><p className="mt-1 text-xs leading-5 text-slate-500">La mutation est atomique : agence, équipe, zones, référent et objectifs automatiques restent cohérents. Les objectifs personnalisés sont conservés.</p></div><label className="block text-sm">Rôle<select disabled={busy || selfId === id} className={input} value={assignment.role} onChange={e => { const nextRole = e.target.value; setAssignment({ ...assignment, role: nextRole, agenceId: ['dg', 'admin'].includes(nextRole) ? '' : assignment.agenceId, equipeId: ['responsable', 'dg', 'admin'].includes(nextRole) ? '' : assignment.equipeId }); }}><option value="agent">Agent de collecte</option><option value="chef">Chef d’équipe</option><option value="responsable">Responsable d’agence</option><option value="dg">Direction générale</option><option value="admin">Administrateur</option></select></label>{assignmentNeedsAgency && <label className="block text-sm">Agence<select required disabled={busy || selfId === id} className={input} value={assignment.agenceId} onChange={e => setAssignment({ ...assignment, agenceId: e.target.value, equipeId: '' })}><option value="">Choisir…</option>{assignmentAgencies.map(a => <option key={a.id} value={a.id}>{a.nom}{a.actif ? '' : ' · inactive'}</option>)}</select></label>}{['agent', 'chef'].includes(assignment.role) && <label className="block text-sm">Équipe<select required={assignmentNeedsTeam} disabled={busy || selfId === id || !assignment.agenceId} className={input} value={assignment.equipeId} onChange={e => setAssignment({ ...assignment, equipeId: e.target.value })}><option value="">{assignment.role === 'chef' ? 'Choisir une équipe…' : 'Sans équipe'}</option>{assignmentTeams.map(t => <option key={t.id} value={t.id}>{t.nom}{t.actif ? '' : ' · inactive'}</option>)}</select></label>}<label className="block text-sm">Motif du changement<textarea required minLength={5} disabled={busy || selfId === id} className={input + ' min-h-24'} value={assignment.motif} onChange={e => setAssignment({ ...assignment, motif: e.target.value })} placeholder="Ex. promotion, mutation, réorganisation…"/></label>{selfId === id && <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-900">La modification de votre propre rôle est interdite pour éviter une perte accidentelle d’accès.</p>}<button className={button + ' !bg-blue-700 !text-white'} disabled={busy || selfId === id || !assignmentChanged || assignment.motif.trim().length < 5 || (assignmentNeedsAgency && !assignment.agenceId) || (assignmentNeedsTeam && !assignment.equipeId)}>Appliquer le rôle et le rattachement</button>{row.role === 'chef' && Boolean(row.equipe_id) && <button type="button" className={button} disabled={busy} onClick={() => { if (window.confirm('Désigner ce chef comme référent ? Les autres chefs conservent leur rôle.')) void mutate('admin_definir_chef', { p_agent_id: id, p_equipe_id: row.equipe_id, p_referent: true }); }}>Désigner comme chef référent</button>}</form></>}
 {['agences', 'equipes', 'zones'].includes(kind) && <StructureEditor kind={kind} id={id} done={done}/>}
 {kind === 'equipes' && <section className={panel}><h3 className="mb-3 font-bold">Membres et chefs</h3>{directory.members.filter(m => m.equipe_id === id).map(m => <p className="border-t py-3 text-sm" key={m.id}>{m.prenom} {m.nom} · {m.role}{m.id === row.chef_id ? ' · Référent' : ''}{!m.actif || m.statut !== 'actif' ? ' · Non actif' : ''}</p>)}<p className="mt-3 text-xs text-slate-500">Les nominations et transferts se font depuis la fiche Utilisateur. Plusieurs chefs peuvent appartenir à cette équipe.</p></section>}
 {['agences', 'equipes', 'zones'].includes(kind) && <StructureStatus kind={kind} id={id} active={row.actif === true} busy={busy} mutate={mutate}/>}
 {((isUser && collector && detailTab === 'zones') || kind === 'equipes') && <section className={panel + ' space-y-3'}><h3 className="font-bold">Zones rattachées</h3>{!zonesReady ? <p>Chargement des zones…</p> : <>{choices.map(z => <label key={text(z, 'id')} className="flex gap-2 text-sm"><input type="checkbox" disabled={busy} checked={zones.includes(text(z, 'id'))} onChange={e => setZones(e.target.checked ? [...zones, text(z, 'id')] : zones.filter(v => v !== z.id))}/>{text(z, 'numero')} · {text(z, 'nom')}</label>)}{!choices.length && <p className="text-sm text-slate-500">Aucune zone disponible dans cette agence.</p>}<button disabled={busy} className={button} onClick={() => void mutate(isUser ? 'admin_gerer_zones_agent' : 'admin_gerer_zones_equipe', { [isUser ? 'p_agent_id' : 'p_equipe_id']: id, p_zone_ids: zones })}>Enregistrer les zones</button></>}</section>}
 </Drawer>;
}
function CreateEntity({ kind, directory, close, done }: {
    kind: string;
    directory: Directory;
    close: () => void;
    done: () => void;
}) {
    const [form, setForm] = useState<Record<string, string>>({ nom: '', prenom: '', email: '', telephone: '', role: 'agent', agence_id: '', equipe_id: '', password: '', numero: '', ville: '', region: '', adresse: '', description: '' }), [busy, setBusy] = useState(false), [error, setError] = useState('');
    const lock = useRef(false);
    const field = (key: string, type = 'text') => <label className="block text-sm" key={key}>{labels[key] || (key === 'password' ? 'Mot de passe' : key)}<input required={['nom', 'prenom', 'email', 'password', 'numero'].includes(key)} type={type} className={input} value={form[key]} onChange={e => setForm({ ...form, [key]: e.target.value })}/></label>;
    async function submit(e: React.FormEvent) { e.preventDefault(); if (lock.current)
        return; lock.current = true; setBusy(true); setError(''); try {
        if (kind === 'utilisateurs')
            await requestAdmin('create-user', form);
        else {
            const rpcName = kind === 'agences' ? 'admin_creer_agence' : kind === 'equipes' ? 'admin_creer_equipe' : 'admin_creer_zone';
            const args: Row = kind === 'agences' ? { p_nom: form.nom.trim(), p_ville: form.ville.trim() || null, p_region: form.region.trim() || null, p_adresse: form.adresse.trim() || null, p_telephone: form.telephone.trim() || null, p_email: form.email.trim() || null } : kind === 'equipes' ? { p_nom: form.nom.trim(), p_agence_id: form.agence_id, p_description: form.description.trim() || null } : { p_numero: Number(form.numero), p_nom: form.nom.trim() || null, p_agence_id: form.agence_id };
            const r = await supabase.rpc(rpcName, args);
            assertRpc(r.data, r.error);
        }
        done();
    }
    catch (e) {
        setError(e instanceof Error ? e.message : 'Création impossible.');
    }
    finally {
        lock.current = false;
        setBusy(false);
    } }
    return <Drawer title={'Créer · ' + kind} close={close} busy={busy}><form onSubmit={submit} className={panel}><fieldset disabled={busy} className="space-y-4">{field('nom')}{kind === 'utilisateurs' && <>{field('prenom')}{field('email', 'email')}{field('telephone')}{field('password')}<button type="button" className={button} onClick={() => setForm({ ...form, password: password() })}>Générer un mot de passe</button><label className="block text-sm">Rôle<select className={input} value={form.role} onChange={e => setForm({ ...form, role: e.target.value, equipe_id: '' })}>{['agent', 'chef', 'responsable', 'dg'].map(r => <option key={r}>{r}</option>)}</select></label></>}{kind === 'agences' && <>{field('ville')}{field('region')}{field('adresse')}{field('telephone')}{field('email', 'email')}</>}{kind === 'equipes' && field('description')}{kind === 'zones' && field('numero', 'number')}{kind !== 'agences' && <label className="block text-sm">Agence<select required={kind !== 'utilisateurs' || form.role !== 'dg'} className={input} value={form.agence_id} onChange={e => setForm({ ...form, agence_id: e.target.value, equipe_id: '' })}><option value="">Choisir…</option>{directory.agencies.filter(a => a.actif).map(a => <option key={a.id} value={a.id}>{a.nom}</option>)}</select></label>}{kind === 'utilisateurs' && ['agent', 'chef'].includes(form.role) && <label className="block text-sm">Équipe<select required={form.role === 'chef'} className={input} value={form.equipe_id} onChange={e => setForm({ ...form, equipe_id: e.target.value })}><option value="">Sans équipe</option>{directory.teams.filter(t => t.actif && t.agence_id === form.agence_id).map(t => <option key={t.id} value={t.id}>{t.nom}</option>)}</select></label>}{error && <p role="alert" className="text-red-700">{error}</p>}<button className={button + ' !bg-blue-700 !text-white'}>{busy ? 'Création…' : 'Créer'}</button></fieldset></form></Drawer>;
}
function StructureStatus({ kind, id, active, busy, mutate }: {
    kind: string;
    id: string;
    active: boolean;
    busy: boolean;
    mutate: (name: string, args: Row) => void;
}) {
    const [motif, setMotif] = useState('');
    const noun = kind === 'agences' ? 'agence' : kind === 'equipes' ? 'équipe' : 'zone';
    const rpc = kind === 'agences' ? 'admin_toggle_agence' : kind === 'equipes' ? 'admin_toggle_equipe' : 'admin_toggle_zone';
    const idKey = kind === 'agences' ? 'p_agence_id' : kind === 'equipes' ? 'p_equipe_id' : 'p_zone_id';
    return <section className={panel + ' space-y-3'}><div><h3 className="font-bold">État de la structure</h3><p className="mt-1 text-sm text-slate-500">L’archivage conserve les fiches et l’historique. Les rattachements actifs doivent être retirés avant l’archivage.</p></div><label className="block text-sm">Motif<textarea required minLength={5} disabled={busy} className={input + ' min-h-20'} value={motif} onChange={e => setMotif(e.target.value)} placeholder={active ? 'Ex. fermeture ou réorganisation…' : 'Ex. réouverture de la structure…'}/></label><button className={button + (active ? ' text-amber-800' : ' !bg-emerald-700 !text-white')} disabled={busy || motif.trim().length < 5} onClick={() => { const verb = active ? 'archiver' : 'réactiver'; if (window.confirm(`Confirmer : ${verb} cette ${noun} ?`)) mutate(rpc, { [idKey]: id, p_actif: !active, p_motif: motif.trim() }); }}>{active ? `Archiver cette ${noun}` : `Réactiver cette ${noun}`}</button></section>;
}
function StructureEditor({ kind, id, done }: {
    kind: string;
    id: string;
    done: () => void;
}) {
    const [form, setForm] = useState<Record<string, string> | null>(null), [motif, setMotif] = useState(''), [error, setError] = useState(''), [busy, setBusy] = useState(false);
    const lock = useRef(false);
    const fields = kind === 'agences' ? ['nom', 'ville', 'region', 'adresse', 'telephone', 'email'] : kind === 'equipes' ? ['nom', 'description'] : ['nom', 'numero'];
    useEffect(() => { let live = true; async function load() { const r = await supabase.from(kind).select('*').eq('id', id).single(); if (!live)
        return; if (r.error || !r.data)
        setError('Détail indisponible.');
    else
        setForm(Object.fromEntries(Object.entries(r.data).map(([k, v]) => [k, String(v ?? '')]))); } void load(); return () => { live = false; }; }, [id, kind]);
    return <form className={panel + ' space-y-3'} onSubmit={async (e) => { e.preventDefault(); if (lock.current || !form)
        return; lock.current = true; setBusy(true); setError(''); try {
        const rpcName = kind === 'agences' ? 'admin_editer_agence' : kind === 'equipes' ? 'admin_editer_equipe' : 'admin_editer_zone';
        const args: Row = kind === 'agences' ? { p_agence_id: id, p_nom: form.nom.trim(), p_ville: form.ville?.trim() || null, p_region: form.region?.trim() || null, p_adresse: form.adresse?.trim() || null, p_telephone: form.telephone?.trim() || null, p_email: form.email?.trim() || null, p_motif: motif.trim() } : kind === 'equipes' ? { p_equipe_id: id, p_nom: form.nom.trim(), p_description: form.description?.trim() || null, p_motif: motif.trim() } : { p_zone_id: id, p_numero: Number(form.numero), p_nom: form.nom?.trim() || null, p_motif: motif.trim() };
        const r = await supabase.rpc(rpcName, args);
        assertRpc(r.data, r.error);
        done();
    }
    catch (e) {
        setError(e instanceof Error ? e.message : 'Modification refusée.');
    }
    finally {
        lock.current = false;
        setBusy(false);
    } }}><h3 className="font-bold">Informations</h3>{error && <p role="alert" className="text-red-700">{error}</p>}{form && <fieldset disabled={busy} className="space-y-3">{fields.map(k => <label className="block text-sm" key={k}>{labels[k]}<input required={['nom', 'numero'].includes(k)} type={k === 'numero' ? 'number' : k === 'email' ? 'email' : 'text'} className={input} value={form[k] || ''} onChange={e => setForm({ ...form, [k]: e.target.value })}/></label>)}<label className="block text-sm">Motif de la modification<textarea required minLength={5} className={input + ' min-h-24'} value={motif} onChange={e => setMotif(e.target.value)} placeholder="Ex. correction, réorganisation…"/></label><button disabled={motif.trim().length < 5} className={button}>{busy ? 'Enregistrement…' : 'Enregistrer les informations'}</button></fieldset>}</form>;
}
