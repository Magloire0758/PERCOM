'use client'

import ObjectivePeriodFields from './ObjectivePeriodFields'
import { objectivePeriod, storedObjectivePeriod, objectiveStorage, objectiveValues } from '@/lib/consolidated-objectives'
import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { Plus, Pencil, Pause, Play, Trash2 } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { fetchAllRows } from '@/lib/supabase-pagination'
import { formatNumber, todayLome, validPeriod } from '@/lib/agent-reporting'
import { agencyButton as button, agencyInput as input, agencyPanel as panel, ReadState, CollectiveGoals, type MemberOption, type TeamOption } from './AgencyWorkspace'
import { useTeamRpc } from '@/lib/use-team-rpc'
import type { Objectives } from '@/lib/agent-reporting'
import ObjectiveProgressCards from './ObjectiveProgressCards'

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

export function AgencyProfile({ self, onSaved }: { self: AgencySelf; onSaved: (p: Partial<AgencySelf>) => void }) {
  const [form,setForm] = useState({ nom:self.nom,prenom:self.prenom,telephone:self.telephone || '' }), [busy,setBusy]=useState(false),[error,setError]=useState(''),[success,setSuccess]=useState(false)
  const lock=useRef(false)
  async function save(e: FormEvent) { e.preventDefault(); if (lock.current) return; lock.current=true; setBusy(true); setError(''); setSuccess(false)
    try { const payload={ nom:form.nom.trim(),prenom:form.prenom.trim(),telephone:form.telephone.trim() }; const r=await supabase.from('agents').update(payload).eq('id',self.id).select('id').single(); if(r.error || !r.data) throw new Error('Profil non enregistré. Vérifiez vos droits et réessayez.'); onSaved(payload); setSuccess(true) } catch(e) { setError((e as Error).message) } finally { lock.current=false;setBusy(false) }
  }
  return <div className="max-w-2xl space-y-6"><div><p className="text-xs font-bold uppercase tracking-widest text-blue-700">Mon compte</p><h2 className="mt-2 text-3xl font-bold">Informations personnelles</h2></div><form className={panel + ' space-y-5'} onSubmit={save}>{(['prenom','nom','telephone'] as const).map(k => <label className="block text-sm" key={k}>{({prenom:'Prénom',nom:'Nom',telephone:'Téléphone'})[k]}<input required={k!=='telephone'} className={input + ' mt-1'} value={form[k]} onChange={e => { setForm({ ...form,[k]:e.target.value }); setSuccess(false) }} /></label>)}<p className="text-sm text-slate-500">Responsable · {self.agences?.nom} · Les habilitations sont gérées par l’administration.</p>{error && <p role="alert" className="text-sm text-red-700">{error}</p>}{success && <p role="status" className="text-sm text-emerald-700">Profil enregistré.</p>}<button disabled={busy} className={button + ' !bg-blue-700 !text-white'}>{busy ? 'Enregistrement…' : 'Enregistrer le profil'}</button></form></div>
}
