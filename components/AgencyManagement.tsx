'use client'

import ObjectivePeriodFields from './ObjectivePeriodFields'
import { objectivePeriod, storedObjectivePeriod, objectiveStorage, objectiveValues } from '@/lib/consolidated-objectives'
import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { Plus, Pencil, Pause, Play, Trash2, ArrowLeft, RefreshCw } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { fetchAllRows } from '@/lib/supabase-pagination'
import { COLONNES_ECART, getEcart, getManquant, getSurplus, lignesEcart, type FicheAvecEcart, type LigneEcart, type TypeEcart } from '@/lib/ecarts'
import { formatDate, formatNumber, todayLome, validPeriod } from '@/lib/agent-reporting'
import { agencyButton as button, agencyInput as input, agencyPanel as panel, ReadState, CollectiveGoals, type MemberOption, type TeamOption } from './AgencyWorkspace'
import { useTeamRpc } from '@/lib/use-team-rpc'
import type { Objectives } from '@/lib/agent-reporting'
import RegularisationModal from './RegularisationModal'
import EcartHistorique from './EcartHistorique'
import ObjectiveProgressCards from './ObjectiveProgressCards'
import { DecisionSheet } from './TeamWorkspace'
import type { QueueRow } from '@/lib/team-reporting'

export type AgencyPerson = MemberOption & { role: string; actif: boolean; statut: string; telephone?: string | null; email?: string | null }
export type AgencySelf = AgencyPerson & { agence_id: string; agences: { nom: string } | null }
type Goal = { id: string; titre: string; type_cible: string; agent_id: string | null; equipe_id: string | null; agence_id: string | null; date_debut: string | null; date_fin: string | null; mois: number | null; annee: number | null; statut_objectif: string; type_periodicite: string; description: string | null; [key: string]: unknown }
const targets = [
  ['cible_montant_smart','Montant collecté'], ['cible_montant_caisse','Montant caisse'], ['cible_commissions','Commissions'], ['cible_comptes_dat','Comptes ouverts'], ['cible_adhesions','Adhésions'], ['cible_lyde_cash','Lydé Cash'],
  ['cible_reactivations_nb','Réactivations effectives · nombre'], ['cible_reactivations_montant','Réactivations · montant'], ['cible_augmentations_nb','Augmentations · nombre'], ['cible_augmentations_montant','Augmentations · hausse'],
  ['cible_assurances_nb','Assurances · nombre'], ['cible_assurances_montant','Assurances · montant'], ['cible_depot_dat','Dépôts DAT'], ['cible_depot_dav','Dépôts DAV'], ['cible_depot_pe','Dépôts PE'],
] as const

export function AgencyObjectives({ self, members, teams, onChange }: { self: AgencySelf; members: AgencyPerson[]; teams: TeamOption[]; onChange: () => void }) {
  const [goals, setGoals] = useState<Goal[]>([]), [error, setError] = useState(''), [busy, setBusy] = useState(true)
  const [edit, setEdit] = useState<Goal | 'new' | null>(null), [pending, setPending] = useState(''), [query, setQuery] = useState('')
  const [progressVersion, setProgressVersion] = useState(0)
  const [date, setDate] = useState(todayLome), [scope, setScope] = useState('agence'), [target, setTarget] = useState(self.agence_id)
  const lock = useRef(false)
  const load = useCallback(async () => {
    setBusy(true); setError('')
    try {
      const r = await fetchAllRows<Goal>((from,to) => supabase.from('objectifs').select('*').or(`agence_id.eq.${self.agence_id},type_cible.eq.global`).order('created_at', { ascending: false }).order('id').range(from,to))
      if (r.error) throw r.error
      setGoals(r.data || []); setProgressVersion(v=>v+1)
    } catch { setGoals([]); setError('Impossible de charger les objectifs.') } finally { setBusy(false) }
  }, [self.agence_id])
  useEffect(() => { const timer=setTimeout(()=>void load(),0); return()=>clearTimeout(timer) }, [load])
  // Global and agency objectives remain read-only until the agency writing policy is confirmed.
  const writable = (g: Goal) => ['agent','equipe'].includes(g.type_cible) && g.agence_id === self.agence_id
  async function change(g: Goal, remove: boolean) {
    if (lock.current || !writable(g)) return
    if (remove && !window.confirm(`Supprimer l’objectif « ${g.titre} » ?`)) return
    lock.current = true; setPending(g.id); setError('')
    try {
      const q = remove ? supabase.from('objectifs').delete() : supabase.from('objectifs').update({ statut_objectif: g.statut_objectif === 'actif' ? 'suspendu' : 'actif' })
      const r = await q.eq('id',g.id).eq('agence_id', self.agence_id).select('id').single()
      if (r.error || !r.data) throw new Error(r.error?.message || 'Modification refusée ou objectif introuvable.')
      await load(); onChange()
    } catch (e) { setError(e instanceof Error ? e.message : 'Modification impossible.') } finally { lock.current = false; setPending('') }
  }
  const shown = goals.filter(g => g.titre.toLocaleLowerCase().includes(query.toLocaleLowerCase()))
  return <div className="space-y-6"><div className="flex flex-wrap justify-between gap-4"><div><p className="text-xs font-bold uppercase tracking-widest text-blue-700">Progression</p><h2 className="mt-2 text-3xl font-bold">Des objectifs mesurables</h2><p className="mt-2 text-sm text-slate-500">Chaque cible est évaluée sur sa propre période et son périmètre.</p></div><button className={button + ' self-start !bg-blue-700 !text-white'} onClick={() => setEdit('new')}><Plus size={16} />Nouvel objectif</button></div>
    <div className={panel + ' grid gap-3 md:grid-cols-3'}><label className="text-sm font-medium text-slate-600">Périmètre<select className={input + ' mt-1'} value={scope} onChange={e => { setScope(e.target.value); setTarget(e.target.value === 'agence' ? self.agence_id : '') }}><option value="agence">Agence</option><option value="equipe">Équipe</option><option value="agent">Individuel</option></select></label><label className="text-sm font-medium text-slate-600">Cible<select className={input + ' mt-1'} value={target} onChange={e => setTarget(e.target.value)}><option value="">Choisir une cible</option>{scope === 'agence' ? <option value={self.agence_id}>{self.agences?.nom || 'Mon agence'}</option> : scope === 'equipe' ? teams.map(t => <option key={t.id} value={t.id}>{t.nom}</option>) : members.map(m => <option key={m.id} value={m.id}>{m.prenom} {m.nom}</option>)}</select></label><label className="text-sm font-medium text-slate-600">Actifs à la date du<input type="date" className={input + ' mt-1'} value={date} onChange={e => setDate(e.target.value)} /></label></div>
    {target && date && (scope === 'agent' ? <IndividualGoals key={target + date + progressVersion} id={target} date={date} /> : <CollectiveGoals key={target + date + progressVersion} type={scope as 'equipe' | 'agence'} id={target} date={date} />)}
    <section className={panel}><div className="mb-5 flex flex-wrap justify-between gap-3"><h3 className="text-lg font-bold">Catalogue des objectifs</h3><input aria-label="Rechercher un objectif" className={input + ' max-w-xs'} value={query} onChange={e => setQuery(e.target.value)} placeholder="Rechercher un objectif…" /></div><p className="mb-4 text-xs text-slate-500">Objectifs globaux et d’agence en lecture seule. La gestion des comptes reste réservée à l’administration.</p><ReadState busy={busy} error={error} retry={load} /><div className="space-y-3">{shown.map(g => <article key={g.id} className="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-slate-200 p-4"><div><h4 className="font-semibold">{g.titre}</h4><p className="mt-1 text-xs text-slate-500">{g.type_cible} · {g.statut_objectif || 'actif'} · {storedObjectivePeriod(g).debut || 'Période à régulariser'} – {storedObjectivePeriod(g).fin}</p><div className="mt-2 flex flex-wrap gap-x-4 gap-y-1 text-xs text-slate-500">{targets.filter(([key]) => Number(g[key]) > 0).map(([key,label]) => <span key={key}>{label} : {formatNumber(Number(g[key]))}</span>)}</div></div>{writable(g) && <div className="flex gap-2"><button aria-label={`Modifier ${g.titre}`} className={button} disabled={!!pending} onClick={() => setEdit(g)}><Pencil size={15} /></button><button aria-label={`${g.statut_objectif === 'actif' ? 'Suspendre' : 'Activer'} ${g.titre}`} className={button} disabled={!!pending} onClick={() => void change(g,false)}>{g.statut_objectif === 'actif' ? <Pause size={15} /> : <Play size={15} />}</button><button aria-label={`Supprimer ${g.titre}`} className={button} disabled={!!pending} onClick={() => void change(g,true)}><Trash2 size={15} /></button></div>}</article>)}{!busy && !error && !shown.length && <p className="py-6 text-sm text-slate-500">Aucun objectif trouvé.</p>}</div></section>
    {edit && <GoalEditor goal={edit === 'new' ? null : edit} self={self} members={members} teams={teams} onClose={() => setEdit(null)} onDone={() => { setEdit(null); void load(); onChange() }} />}
  </div>
}
function IndividualGoals({ id, date }: { id: string; date: string }) {
  const rpc = useTeamRpc<Objectives>('agent_objectifs_avec_progression', { p_agent_id: id, p_date: date })
  return <section className={panel}><h3 className="mb-4 font-bold">Progression du collaborateur</h3><ReadState {...rpc} retry={rpc.refresh}/>{rpc.data && <ObjectiveProgressCards goals={rpc.data.objectifs.map(o=>({...o,progressions:o.progressions.map(p=>({...p,mesurable:p.realise!==null && p.pct!==null}))}))}/>}</section>
}
function GoalEditor({ goal, self, members, teams, onClose, onDone }: { goal: Goal | null; self: AgencySelf; members: AgencyPerson[]; teams: TeamOption[]; onClose: () => void; onDone: () => void }) {
  const month = goal ? storedObjectivePeriod(goal) : objectivePeriod('mensuel',todayLome())!
  const [form, setForm] = useState({ titre: goal?.titre || '', type: goal?.type_cible || 'agent', cible: goal?.agent_id || goal?.equipe_id || '', debut: month.debut, fin: month.fin, periodicite: goal?.type_periodicite || 'mensuel', description: goal?.description || '' })
  const [values, setValues] = useState<Record<string,string>>(() => Object.fromEntries(targets.map(([key]) => [key, String(goal?.[key] ?? (key === 'cible_montant_smart' ? goal?.cible_montant ?? '' : ''))])))
  const [busy, setBusy] = useState(false), [error,setError] = useState('')
  const dialog = useRef<HTMLDialogElement>(null), lock = useRef(false)
  useEffect(() => { dialog.current?.showModal() }, [])
  async function save(e: FormEvent) {
    e.preventDefault(); if (lock.current) return
    const allowed = form.type === 'agent' ? members.some(m => m.id === form.cible) : form.type === 'equipe' && teams.some(t => t.id === form.cible)
    if (!allowed || !validPeriod({ debut: form.debut, fin: form.fin }) || !form.titre.trim() || Object.values(values).some(v => !Number.isFinite(Number(v)) || Number(v) < 0)) { setError('Vérifiez la cible, la période et les valeurs positives ou nulles.'); return }
    lock.current = true; setBusy(true); setError('')
    try {
      const payload = { titre: form.titre.trim(), ...(!goal ? { type_cible: form.type, agent_id: form.type === 'agent' ? form.cible : null, equipe_id: form.type === 'equipe' ? form.cible : null, agence_id: self.agence_id } : {}), ...(!goal ? objectiveStorage(form.periodicite,form.debut) : {}), description: form.description.trim(), statut_objectif: goal?.statut_objectif || 'actif', cible_montant:null, ...objectiveValues(values) }
      const q = goal ? supabase.from('objectifs').update(payload).eq('id',goal.id).eq('agence_id',self.agence_id) : supabase.from('objectifs').insert(payload)
      const r = await q.select('id').single()
      if (r.error || !r.data) throw new Error(r.error?.message || 'Objectif non enregistré. Vérifiez vos droits et réessayez.')
      onDone()
    } catch (e) { setError(e instanceof Error ? e.message : 'Enregistrement impossible.') } finally { lock.current = false; setBusy(false) }
  }
  return <dialog ref={dialog} aria-labelledby="goal-title" onCancel={e => { e.preventDefault(); if (!busy) onClose() }} className="m-auto max-h-[92vh] w-[calc(100%-2rem)] max-w-4xl rounded-3xl bg-white p-0 text-slate-900 shadow-2xl backdrop:bg-slate-950/60"><form onSubmit={save}><header className="sticky top-0 z-10 flex items-center justify-between border-b bg-white p-5"><h2 id="goal-title" className="text-xl font-bold">{goal ? 'Modifier l’objectif' : 'Nouvel objectif'}</h2><button type="button" className={button} disabled={busy} onClick={onClose}>Fermer</button></header><fieldset disabled={busy} className="space-y-5 p-6"><label className="block text-sm">Titre<input required className={input + ' mt-1'} value={form.titre} onChange={e => setForm({ ...form,titre:e.target.value })} /></label><div className="grid gap-4 sm:grid-cols-2"><label className="text-sm">Périmètre<select disabled={!!goal} className={input + ' mt-1'} value={form.type} onChange={e => setForm({ ...form,type:e.target.value,cible:'' })}><option value="agent">Collaborateur</option><option value="equipe">Équipe</option></select></label><label className="text-sm">Cible<select required disabled={!!goal} className={input + ' mt-1'} value={form.cible} onChange={e => setForm({ ...form,cible:e.target.value })}><option value="">Choisir…</option>{form.type === 'agent' ? members.map(m => <option key={m.id} value={m.id}>{m.prenom} {m.nom}</option>) : teams.map(t => <option key={t.id} value={t.id}>{t.nom}</option>)}</select></label></div><ObjectivePeriodFields disabled={!!goal} value={form} onChange={next=>setForm({...form,...next})}/><p className="text-xs text-slate-500">Montants en FCFA. Laissez vide une mesure non suivie. Zéro est un objectif explicite.</p><div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">{targets.map(([key,label]) => <label key={key} className="text-xs text-slate-500">{label}<input type="number" min="0" step={key.endsWith('_nb') || ['cible_comptes_dat','cible_adhesions','cible_lyde_cash'].includes(key) ? '1' : '0.01'} className={input + ' mt-1'} value={values[key]} onChange={e => setValues({ ...values,[key]:e.target.value })} /></label>)}</div><label className="block text-sm">Description<textarea className={input + ' mt-1'} value={form.description} onChange={e => setForm({ ...form,description:e.target.value })} /></label>{error && <p role="alert" className="text-sm text-red-700">{error}</p>}<button className={button + ' !bg-blue-700 !text-white'}>{busy ? 'Enregistrement…' : 'Enregistrer l’objectif'}</button></fieldset></form></dialog>
}

type Gap = FicheAvecEcart & { id: string; agent_id: string; date: string; statut_validation: 'en_attente' | 'a_corriger' | 'validee'; agents: { nom: string; prenom: string; agences: { nom: string } | null } }
export function AgencyGaps({ agencyId, members, onChange }: { agencyId: string; members: AgencyPerson[]; onChange: () => void }) {
  const [rows,setRows] = useState<Gap[]>([]), [busy,setBusy] = useState(true), [error,setError] = useState('')
  const [kind,setKind] = useState('restants'), [member,setMember] = useState(''), [page,setPage] = useState(1)
  const [selected,setSelected] = useState<Gap | null>(null), [selType,setSelType] = useState<TypeEcart>('manquant'), [regul,setRegul] = useState(false), [detail,setDetail] = useState<QueueRow | null>(null)
  // Background refreshes of the same agency keep the list on screen (no flicker).
  const loadedFor = useRef('')
  const load = useCallback(async () => {
    const background = loadedFor.current === agencyId
    if (!background) { setBusy(true); setError('') }
    try {
      const r = await fetchAllRows<Gap>((from,to) => supabase.from('fiches_journalieres').select(`id,agent_id,date,statut_validation,${COLONNES_ECART},agents!fiches_journalieres_agent_id_fkey!inner(nom,prenom,agence_id,role,agences(nom))`).eq('agents.agence_id',agencyId).in('agents.role',['agent','chef']).order('date',{ ascending:false }).order('id').range(from,to).returns<Gap[]>())
      if (r.error) throw r.error
      setRows((r.data || []).filter(r => lignesEcart(r).length > 0)); setError(''); loadedFor.current = agencyId
    } catch { if (!background) { setRows([]); setError('Impossible de charger les écarts. Aucun total partiel n’est affiché.') } } finally { setBusy(false) }
  },[agencyId])
  useEffect(() => { const initial=setTimeout(()=>void load(),0); const timer=setInterval(() => { if (document.visibilityState === 'visible') void load() },60000); window.addEventListener('focus',load); return () => { clearTimeout(initial); clearInterval(timer); window.removeEventListener('focus',load) } },[load])
  // Fiche v2 : une ligne par type d'écart (une fiche mixte apparaît en manquant ET en surplus).
  const filtered: { r: Gap; l: LigneEcart }[] = rows.filter(r => !member || r.agent_id === member)
    .flatMap(r => lignesEcart(r).map(l => ({ r, l })))
    .filter(({ l }) => kind === 'soldes' ? l.restant === 0 : kind === 'manquants' ? l.type === 'manquant' && l.restant > 0 : kind === 'surplus' ? l.type === 'surplus' && l.restant > 0 : l.restant > 0)
  const total = (positive: boolean) => filtered.reduce((s,{ l }) => s + ((l.type === 'manquant') === positive ? l.restant : 0),0)
  const selLigne = selected ? lignesEcart(selected).find(l => l.type === selType) ?? null : null
  return <div className="space-y-5"><div className="flex justify-between"><div><p className="text-xs font-bold uppercase tracking-widest text-blue-700">Suivi opérationnel</p><h2 className="mt-2 text-3xl font-bold">Écarts & régularisations</h2><p className="mt-2 text-sm text-slate-500">Toutes dates et tous statuts · Restants par fiche, sans compensation.</p></div><button className={button + ' self-start'} aria-label="Actualiser les écarts" onClick={() => void load()}><RefreshCw size={16} /></button></div><div className={panel + ' flex flex-wrap gap-3'}><select aria-label="Type d’écart" className={input + ' !w-auto'} value={kind} onChange={e => { setKind(e.target.value); setPage(1) }}><option value="restants">Tous les restants</option><option value="manquants">Manquants</option><option value="surplus">Surplus</option><option value="soldes">Soldés</option></select><select aria-label="Collaborateur des écarts" className={input + ' !w-auto'} value={member} onChange={e => { setMember(e.target.value); setPage(1) }}><option value="">Tous les collaborateurs</option>{members.map(m => <option key={m.id} value={m.id}>{m.prenom} {m.nom}</option>)}</select></div><ReadState busy={busy} error={error} retry={load} />{!busy && !error && <><div className="grid gap-4 sm:grid-cols-2"><div className={panel}><p className="text-sm text-slate-500">Manquant restant · Filtres sélectionnés</p><p className="mt-2 text-2xl font-bold text-red-700">{formatNumber(total(true))} F</p></div><div className={panel}><p className="text-sm text-slate-500">Surplus restant · Filtres sélectionnés</p><p className="mt-2 text-2xl font-bold text-blue-700">{formatNumber(total(false))} F</p></div></div><div className="grid items-start gap-5 xl:grid-cols-[1.2fr_1fr]"><section className={panel}><div className="space-y-2">{filtered.slice((page-1)*20,page*20).map(({ r, l }) => <button key={`${r.id}-${l.type}`} className={'flex w-full justify-between gap-4 rounded-xl border p-4 text-left hover:bg-blue-50 ' + (selected?.id === r.id && selType === l.type ? 'border-blue-500 bg-blue-50' : 'border-slate-200')} onClick={() => { setSelected(r); setSelType(l.type); setRegul(false) }}><span><strong className="block text-sm">{r.agents.prenom} {r.agents.nom}</strong><span className="text-xs text-slate-500">{formatDate(r.date)} · {r.statut_validation || 'en_attente'}</span></span><span className="text-right"><strong className="block text-sm">{formatNumber(l.restant)} F</strong><span className="text-xs text-slate-500">{l.type === 'manquant' ? 'Manquant' : 'Surplus'} restant</span></span></button>)}{!filtered.length && <p className="py-8 text-center text-sm text-slate-500">Aucun écart pour ces filtres.</p>}</div><div className="mt-4 flex items-center justify-between text-sm"><span>{filtered.length} écart(s) · Page {page}</span><div className="flex gap-2"><button className={button} disabled={page===1} onClick={() => setPage(page-1)}>Précédent</button><button className={button} disabled={page*20>=filtered.length} onClick={() => setPage(page+1)}>Suivant</button></div></div></section>{selected && selLigne && <section className={panel}><button className={button} onClick={() => setSelected(null)}><ArrowLeft size={15} />Fermer le détail</button><h3 className="mt-5 text-lg font-bold">{selected.agents.prenom} {selected.agents.nom}</h3><p className="mt-1 text-sm text-slate-500">Fiche du {formatDate(selected.date)}</p><div className="my-5 space-y-2 text-sm"><p>{selType === 'manquant' ? 'Manquant' : 'Surplus'} initial : {formatNumber(selLigne.montant)} F</p><p>Régularisé : {formatNumber(selLigne.regularise)} F</p><p className="font-bold">Restant : {formatNumber(selLigne.restant)} F</p></div><div className="mb-5 flex flex-wrap gap-2"><button className={button} onClick={() => setDetail({ fiche_id:selected.id, agent_id:selected.agent_id, ...selected.agents, membre_actif:true, est_moi:false, date:selected.date, anciennete_jours:0, statut:selected.statut_validation, smart:selected.montant_smart ?? selected.montant_mobilise ?? 0, caisse:selected.montant_caisse ?? selected.montant_rapporte ?? 0, ecart:getEcart(selected), peut_traiter:selected.statut_validation !== 'validee' })}>Ouvrir la fiche</button>{selLigne.restant>0 && <button className={button + ' !bg-blue-700 !text-white'} onClick={() => setRegul(true)}>Régulariser</button>}</div><EcartHistorique ficheId={selected.id} ecartTotal={selLigne.montant} montantRegularise={selLigne.regularise} isManquant={selType === 'manquant'} type={getManquant(selected) > 0 && getSurplus(selected) > 0 ? selType : undefined} /></section>}</div></>}{regul && selected && <RegularisationModal fiche={selected} typeInitial={selType} onClose={() => setRegul(false)} onSuccess={() => { setRegul(false); setSelected(null); void load(); onChange() }} />}{detail && <DecisionSheet row={detail} onClose={() => setDetail(null)} onDone={() => { setDetail(null); setSelected(null); void load(); onChange() }} />}</div>
}

export function AgencyProfile({ self, onSaved }: { self: AgencySelf; onSaved: (p: Partial<AgencySelf>) => void }) {
  const [form,setForm] = useState({ nom:self.nom,prenom:self.prenom,telephone:self.telephone || '' }), [busy,setBusy]=useState(false),[error,setError]=useState(''),[success,setSuccess]=useState(false)
  const lock=useRef(false)
  async function save(e: FormEvent) { e.preventDefault(); if (lock.current) return; lock.current=true; setBusy(true); setError(''); setSuccess(false)
    try { const payload={ nom:form.nom.trim(),prenom:form.prenom.trim(),telephone:form.telephone.trim() }; const r=await supabase.from('agents').update(payload).eq('id',self.id).select('id').single(); if(r.error || !r.data) throw new Error('Profil non enregistré. Vérifiez vos droits et réessayez.'); onSaved(payload); setSuccess(true) } catch(e) { setError((e as Error).message) } finally { lock.current=false;setBusy(false) }
  }
  return <div className="max-w-2xl space-y-6"><div><p className="text-xs font-bold uppercase tracking-widest text-blue-700">Mon compte</p><h2 className="mt-2 text-3xl font-bold">Informations personnelles</h2></div><form className={panel + ' space-y-5'} onSubmit={save}>{(['prenom','nom','telephone'] as const).map(k => <label className="block text-sm" key={k}>{({prenom:'Prénom',nom:'Nom',telephone:'Téléphone'})[k]}<input required={k!=='telephone'} className={input + ' mt-1'} value={form[k]} onChange={e => { setForm({ ...form,[k]:e.target.value }); setSuccess(false) }} /></label>)}<p className="text-sm text-slate-500">Responsable · {self.agences?.nom} · Les habilitations sont gérées par l’administration.</p>{error && <p role="alert" className="text-sm text-red-700">{error}</p>}{success && <p role="status" className="text-sm text-emerald-700">Profil enregistré.</p>}<button disabled={busy} className={button + ' !bg-blue-700 !text-white'}>{busy ? 'Enregistrement…' : 'Enregistrer le profil'}</button></form></div>
}
