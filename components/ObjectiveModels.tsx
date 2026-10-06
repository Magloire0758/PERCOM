'use client'

import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from 'react'
import { CalendarRange, Eye, Pencil, Play, Plus, RefreshCw, Sparkles, UsersRound } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { fetchAllRows } from '@/lib/supabase-pagination'
import { assertRpc, formatDate, formatNumber, todayLome, validDate } from '@/lib/agent-reporting'
import { OBJECTIVE_MEASURES, objectivePeriod, objectiveValues, type ObjectiveFrequency } from '@/lib/consolidated-objectives'

type Agency = { id: string; nom: string; actif?: boolean }
type ObjectiveModel = {
  id: string
  agence_id: string
  type_periodicite: ObjectiveFrequency
  jours_semaine: number[] | null
  titre: string
  description: string | null
  date_debut: string
  date_fin: string | null
  version: number
  actif: boolean
  created_at: string
  updated_at: string
} & Partial<Record<(typeof OBJECTIVE_MEASURES)[number][0], number | null>>

type ManageResult = {
  ok: true
  modele_id: string
  actif?: boolean
  application?: { ok: true; agents: number; objectifs_crees: number; jusqua: string }
}
type PreviewResult = {
  ok: true
  modele_id: string
  agence_id: string
  periodicite: ObjectiveFrequency
  agents: number
  periodes: number
  combinaisons: number
  plafond: number
  autorise: boolean
  date_debut_effective: string | null
  date_fin_effective: string | null
}
type ApplyResult = { ok: true; agents: number; objectifs_crees: number; jusqua: string }

const panel = 'rounded-2xl border border-slate-200 bg-white p-5 shadow-sm lg:p-6'
const input = 'w-full rounded-xl border border-slate-200 bg-white px-3 py-2.5 text-sm text-slate-900 outline-none focus:border-blue-600 focus:ring-2 focus:ring-blue-100 disabled:bg-slate-100 disabled:text-slate-500'
const button = 'inline-flex items-center justify-center gap-2 rounded-xl border border-slate-200 bg-white px-4 py-2.5 text-sm font-semibold text-slate-700 transition hover:border-blue-300 hover:bg-blue-50 focus-visible:outline-2 focus-visible:outline-blue-600 disabled:cursor-not-allowed disabled:opacity-40'
const frequencies: [ObjectiveFrequency, string][] = [['journalier', 'Journalier'], ['mensuel', 'Mensuel'], ['annuel', 'Annuel']]
const weekdays = [[1, 'Lun'], [2, 'Mar'], [3, 'Mer'], [4, 'Jeu'], [5, 'Ven'], [6, 'Sam'], [7, 'Dim']] as const
const frequencyLabel = (value: string) => frequencies.find(([key]) => key === value)?.[1] || value
const agencyName = (agencies: Agency[], id: string) => agencies.find(agency => agency.id === id)?.nom || 'Agence inconnue'
const trackedMeasures = (model: ObjectiveModel) => OBJECTIVE_MEASURES.filter(([key]) => model[key] !== null && model[key] !== undefined)

export default function ObjectiveModels({ agencies, fixedAgencyId, canManage, onChange }: { agencies: Agency[]; fixedAgencyId?: string; canManage: boolean; onChange?: () => void }) {
  const [models, setModels] = useState<ObjectiveModel[]>([])
  const [busy, setBusy] = useState(true), [error, setError] = useState(''), [message, setMessage] = useState('')
  const [agency, setAgency] = useState(fixedAgencyId || ''), [frequency, setFrequency] = useState(''), [state, setState] = useState('actif')
  const [editor, setEditor] = useState<ObjectiveModel | 'new' | null>(null), [application, setApplication] = useState<ObjectiveModel | null>(null), [pending, setPending] = useState('')
  const sequence = useRef(0), lock = useRef(false)
  const load = useCallback(async () => {
    const request = ++sequence.current
    setBusy(true); setError('')
    const result = await fetchAllRows<ObjectiveModel>((from, to) => {
      let query = supabase.from('objectifs_modeles').select('*')
      if (fixedAgencyId) query = query.eq('agence_id', fixedAgencyId)
      return query.order('actif', { ascending: false }).order('updated_at', { ascending: false }).order('id').range(from, to)
    })
    if (request !== sequence.current) return
    if (result.error) { setModels([]); setError('Impossible de charger les modèles d’objectifs.') } else setModels(result.data || [])
    setBusy(false)
  }, [fixedAgencyId])
  useEffect(() => { const timer = setTimeout(() => void load(), 0); return () => clearTimeout(timer) }, [load])
  const shown = useMemo(() => models.filter(model => (!agency || model.agence_id === agency) && (!frequency || model.type_periodicite === frequency) && (state === 'tous' || model.actif === (state === 'actif'))), [models, agency, frequency, state])
  const active = models.filter(model => model.actif).length
  const covered = new Set(models.filter(model => model.actif).map(model => model.agence_id)).size
  async function changeState(model: ObjectiveModel) {
    if (!canManage || lock.current) return
    lock.current = true; setPending(model.id); setError(''); setMessage('')
    try {
      const action = model.actif ? 'desactiver' : 'activer'
      const result = await supabase.rpc('admin_gerer_modele', { p_action: action, p_modele_id: model.id, p_agence_id: null, p_periodicite: null, p_titre: null, p_description: null, p_jours_semaine: null, p_date_debut: null, p_date_fin: null, p_cibles: {} })
      const data = assertRpc<ManageResult>(result.data, result.error)
      setMessage(model.actif ? 'Modèle désactivé. Les objectifs déjà créés sont conservés.' : `Modèle activé${data.application ? ` · ${formatNumber(data.application.objectifs_crees)} objectif(s) créé(s)` : ''}.`)
      await load(); onChange?.()
    } catch (cause) { setError(cause instanceof Error ? cause.message : 'Modification impossible.') } finally { lock.current = false; setPending('') }
  }
  return <div className="space-y-5">
    <section className="overflow-hidden rounded-3xl bg-gradient-to-br from-slate-950 via-blue-950 to-blue-800 p-6 text-white shadow-xl sm:p-8">
      <div className="flex flex-wrap items-start justify-between gap-5"><div className="max-w-3xl"><div className="mb-4 inline-flex items-center gap-2 rounded-full border border-white/15 bg-white/10 px-3 py-1.5 text-xs font-semibold"><Sparkles size={14}/>Attribution automatique</div><h2 className="text-2xl font-bold tracking-tight sm:text-3xl">Modèles individuels par agence</h2><p className="mt-3 max-w-2xl text-sm leading-6 text-blue-100">Chaque nouvel agent ou chef actif reçoit automatiquement les objectifs journalier, mensuel et annuel définis pour son agence. Une personnalisation ultérieure reste possible sur l’objectif individuel.</p></div>{canManage && <button className="inline-flex items-center gap-2 rounded-xl bg-white px-4 py-3 text-sm font-bold text-blue-900 shadow-lg transition hover:bg-blue-50" onClick={() => setEditor('new')}><Plus size={17}/>Créer un modèle</button>}</div>
      <div className="mt-7 grid gap-3 sm:grid-cols-3"><Summary label="Modèles actifs" value={active}/><Summary label="Agences couvertes" value={covered}/><Summary label="Modèles conservés" value={models.length}/></div>
    </section>
    <section className={panel}><div className="grid gap-3 md:grid-cols-3"><label className="text-xs font-semibold text-slate-500">Agence<select className={input + ' mt-1'} disabled={!!fixedAgencyId} value={agency} onChange={event => setAgency(event.target.value)}><option value="">Toutes les agences</option>{agencies.map(item => <option value={item.id} key={item.id}>{item.nom}{item.actif === false ? ' · inactive' : ''}</option>)}</select></label><label className="text-xs font-semibold text-slate-500">Périodicité<select className={input + ' mt-1'} value={frequency} onChange={event => setFrequency(event.target.value)}><option value="">Toutes</option>{frequencies.map(([key, label]) => <option value={key} key={key}>{label}</option>)}</select></label><label className="text-xs font-semibold text-slate-500">État<select className={input + ' mt-1'} value={state} onChange={event => setState(event.target.value)}><option value="actif">Actifs</option><option value="inactif">Inactifs</option><option value="tous">Tous</option></select></label></div><div className="mt-4 flex items-center justify-between gap-3 border-t border-slate-100 pt-4"><p className="text-xs text-slate-500">Un seul modèle actif par agence et par périodicité. La désactivation conserve l’historique.</p><button className={button} onClick={() => void load()} disabled={busy}><RefreshCw size={15}/>Actualiser</button></div></section>
    {message && <p role="status" className="rounded-2xl border border-emerald-200 bg-emerald-50 p-4 text-sm font-medium text-emerald-800">{message}</p>}
    {error && <div role="alert" className="rounded-2xl border border-red-200 bg-red-50 p-4 text-sm text-red-800">{error}<button className={button + ' ml-3'} onClick={() => void load()}>Réessayer</button></div>}
    {busy && <div role="status" className={panel + ' animate-pulse text-sm text-slate-500'}>Chargement des modèles…</div>}
    {!busy && !error && <div className="grid gap-4 lg:grid-cols-2">{shown.map(model => {
      const measures = trackedMeasures(model)
      return <article key={model.id} className="rounded-2xl border border-slate-200 bg-white p-5 shadow-sm transition hover:border-blue-200 hover:shadow-md"><div className="flex items-start justify-between gap-3"><div><div className="flex flex-wrap gap-2"><span className={'rounded-full px-2.5 py-1 text-[11px] font-bold ' + (model.actif ? 'bg-emerald-50 text-emerald-700' : 'bg-slate-100 text-slate-600')}>{model.actif ? 'ACTIF' : 'INACTIF'}</span><span className="rounded-full bg-blue-50 px-2.5 py-1 text-[11px] font-bold text-blue-700">{frequencyLabel(model.type_periodicite)}</span><span className="rounded-full bg-violet-50 px-2.5 py-1 text-[11px] font-bold text-violet-700">VERSION {model.version}</span></div><h3 className="mt-3 text-lg font-bold">{model.titre}</h3><p className="mt-1 text-sm text-slate-500">{agencyName(agencies, model.agence_id)}</p></div><CalendarRange className="text-blue-700" size={23}/></div><p className="mt-4 text-sm text-slate-600">Du {formatDate(model.date_debut)} {model.date_fin ? `au ${formatDate(model.date_fin)}` : 'sans date de fin'}</p>{model.type_periodicite === 'journalier' && <p className="mt-1 text-xs text-slate-500">{model.jours_semaine ? model.jours_semaine.map(day => weekdays.find(([id]) => id === day)?.[1]).filter(Boolean).join(', ') : 'Tous les jours'}</p>}<div className="mt-4 flex flex-wrap gap-2">{measures.slice(0, 5).map(([key, label]) => <span key={key} className="rounded-lg bg-slate-50 px-2.5 py-1.5 text-xs text-slate-600">{label} · <strong>{formatNumber(Number(model[key]))}</strong></span>)}{measures.length > 5 && <span className="rounded-lg bg-slate-100 px-2.5 py-1.5 text-xs font-semibold text-slate-600">+{measures.length - 5} indicateur(s)</span>}{!measures.length && <span className="text-xs text-amber-700">Aucun indicateur renseigné</span>}</div>{model.description && <p className="mt-4 border-t border-slate-100 pt-4 text-xs leading-5 text-slate-500">{model.description}</p>}<div className="mt-5 flex flex-wrap gap-2 border-t border-slate-100 pt-4">{canManage ? <><button className={button} disabled={!!pending} onClick={() => setEditor(model)}><Pencil size={15}/>Modifier</button><button className={button} disabled={!!pending} onClick={() => void changeState(model)}>{model.actif ? 'Désactiver' : <><Play size={15}/>Activer</>}</button>{model.actif && <button className={button + ' !border-blue-200 !bg-blue-50 !text-blue-800'} disabled={!!pending} onClick={() => setApplication(model)}><Eye size={15}/>Aperçu & application</button>}</> : <span className="text-xs text-slate-500">Consultation Direction générale · Gestion réservée à l’Admin et au Responsable de l’agence.</span>}</div></article>
    })}</div>}
    {!busy && !error && !shown.length && <div className={panel + ' py-12 text-center'}><UsersRound className="mx-auto text-slate-300" size={36}/><h3 className="mt-4 font-bold">Aucun modèle pour ces filtres</h3><p className="mt-2 text-sm text-slate-500">Choisissez un autre état ou créez le premier modèle de l’agence.</p></div>}
    {editor && <ModelEditor model={editor === 'new' ? null : editor} agencies={agencies} fixedAgencyId={fixedAgencyId} close={() => setEditor(null)} done={async result => { setEditor(null); setMessage(result); await load(); onChange?.() }}/>} 
    {application && <ApplicationDialog model={application} agency={agencyName(agencies, application.agence_id)} close={() => setApplication(null)} done={async result => { setApplication(null); setMessage(result); await load(); onChange?.() }}/>} 
  </div>
}

function Summary({ label, value }: { label: string; value: number }) {
  return <div className="rounded-2xl border border-white/10 bg-white/10 p-4 backdrop-blur"><p className="text-xs font-medium text-blue-100">{label}</p><p className="mt-2 text-2xl font-bold tabular-nums">{formatNumber(value)}</p></div>
}

function ModelEditor({ model, agencies, fixedAgencyId, close, done }: { model: ObjectiveModel | null; agencies: Agency[]; fixedAgencyId?: string; close: () => void; done: (message: string) => void | Promise<void> }) {
  const start = model?.date_debut || todayLome()
  const [form, setForm] = useState({ agency: model?.agence_id || fixedAgencyId || agencies[0]?.id || '', frequency: model?.type_periodicite || 'mensuel' as ObjectiveFrequency, title: model?.titre || '', description: model?.description || '', start, end: model?.date_fin || '', allDays: model ? model.jours_semaine === null : true, days: model?.jours_semaine || [1, 2, 3, 4, 5] })
  const [values, setValues] = useState<Record<string, string>>(() => Object.fromEntries(OBJECTIVE_MEASURES.map(([key]) => [key, String(model?.[key] ?? '')])))
  const [busy, setBusy] = useState(false), [error, setError] = useState('')
  const dialog = useRef<HTMLDialogElement>(null), lock = useRef(false)
  useEffect(() => { const element = dialog.current, overflow = document.body.style.overflow; element?.showModal(); document.body.style.overflow = 'hidden'; return () => { element?.close(); document.body.style.overflow = overflow } }, [])
  const toggleDay = (day: number) => setForm(current => ({ ...current, days: current.days.includes(day) ? current.days.filter(value => value !== day) : [...current.days, day].sort() }))
  async function save(event: FormEvent) {
    event.preventDefault(); if (lock.current) return
    if (!form.agency || !form.title.trim() || !validDate(form.start) || form.end && (!validDate(form.end) || form.end < form.start)) { setError('Vérifiez l’agence, le titre et les dates d’application.'); return }
    if (form.frequency === 'journalier' && !form.allDays && form.days.length === 0) { setError('Sélectionnez au moins un jour de la semaine.'); return }
    let targets: Record<string, number | null>
    try { targets = objectiveValues(values) } catch (cause) { setError((cause as Error).message); return }
    if (!Object.values(targets).some(value => value !== null)) { setError('Renseignez au moins un indicateur. Une valeur zéro reste un objectif explicite.'); return }
    lock.current = true; setBusy(true); setError('')
    try {
      const response = await supabase.rpc('admin_gerer_modele', { p_action: model ? 'editer' : 'creer', p_modele_id: model?.id || null, p_agence_id: model ? null : form.agency, p_periodicite: model ? null : form.frequency, p_titre: form.title.trim(), p_description: form.description.trim() || null, p_jours_semaine: form.frequency === 'journalier' && !form.allDays ? form.days : null, p_date_debut: form.start, p_date_fin: form.end || null, p_cibles: targets })
      const result = assertRpc<ManageResult>(response.data, response.error)
      const suffix = result.application ? ` · ${formatNumber(result.application.objectifs_crees)} objectif(s) créé(s) pour ${formatNumber(result.application.agents)} collaborateur(s)` : ''
      await done(model ? 'Modèle enregistré. Les objectifs déjà générés restent inchangés.' : `Modèle créé et appliqué${suffix}.`)
    } catch (cause) { setError(cause instanceof Error ? cause.message : 'Enregistrement impossible.') } finally { lock.current = false; setBusy(false) }
  }
  return <dialog ref={dialog} aria-labelledby="model-editor-title" onCancel={event => { event.preventDefault(); if (!busy) close() }} className="m-auto max-h-[92vh] w-[calc(100%-2rem)] max-w-5xl overflow-auto rounded-3xl bg-white p-0 text-slate-900 shadow-2xl backdrop:bg-slate-950/60"><form onSubmit={save}><header className="sticky top-0 z-10 flex items-start justify-between gap-4 border-b border-slate-200 bg-white p-5 sm:p-6"><div><p className="text-xs font-bold uppercase tracking-widest text-blue-700">Modèle automatique</p><h2 id="model-editor-title" className="mt-2 text-xl font-bold">{model ? 'Modifier le modèle' : 'Créer un modèle d’agence'}</h2></div><button type="button" className={button} disabled={busy} onClick={close}>Fermer</button></header><fieldset disabled={busy} className="space-y-6 p-5 sm:p-6"><div className="grid gap-4 md:grid-cols-2"><label className="text-sm font-medium">Agence<select required disabled={!!model || !!fixedAgencyId} className={input + ' mt-1'} value={form.agency} onChange={event => setForm({ ...form, agency: event.target.value })}><option value="">Choisir une agence…</option>{agencies.map(item => <option value={item.id} key={item.id}>{item.nom}</option>)}</select></label><label className="text-sm font-medium">Périodicité<select disabled={!!model} className={input + ' mt-1'} value={form.frequency} onChange={event => setForm({ ...form, frequency: event.target.value as ObjectiveFrequency })}>{frequencies.map(([key, label]) => <option value={key} key={key}>{label}</option>)}</select></label></div><label className="block text-sm font-medium">Titre<input required className={input + ' mt-1'} value={form.title} onChange={event => setForm({ ...form, title: event.target.value })} placeholder="Ex. Objectif mensuel standard"/></label><div className="grid gap-4 md:grid-cols-2"><label className="text-sm font-medium">Début d’application<input required type="date" className={input + ' mt-1'} value={form.start} onChange={event => setForm({ ...form, start: event.target.value })}/></label><label className="text-sm font-medium">Fin d’application · facultative<input type="date" min={form.start} className={input + ' mt-1'} value={form.end} onChange={event => setForm({ ...form, end: event.target.value })}/></label></div>{form.frequency === 'journalier' && <section className="rounded-2xl border border-blue-100 bg-blue-50/60 p-4"><label className="flex items-center gap-2 text-sm font-semibold"><input type="checkbox" checked={form.allDays} onChange={event => setForm({ ...form, allDays: event.target.checked })}/>Appliquer tous les jours</label>{!form.allDays && <div className="mt-4 flex flex-wrap gap-2">{weekdays.map(([day, label]) => <label key={day} className={'cursor-pointer rounded-xl border px-3 py-2 text-sm font-semibold ' + (form.days.includes(day) ? 'border-blue-600 bg-blue-600 text-white' : 'border-slate-200 bg-white text-slate-700')}><input className="sr-only" type="checkbox" checked={form.days.includes(day)} onChange={() => toggleDay(day)}/>{label}</label>)}</div>}</section>}<section><div className="mb-4"><h3 className="font-bold">Indicateurs attribués à chaque collaborateur</h3><p className="mt-1 text-xs text-slate-500">Les valeurs sont répétées à chaque jour, mois ou année généré. Laissez vide un indicateur non suivi ; zéro est une cible explicite.</p></div><div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">{OBJECTIVE_MEASURES.map(([key, label]) => <label key={key} className="text-xs font-medium text-slate-600">{label}<input type="number" min="0" step={key.endsWith('_nb') || ['cible_comptes_dat', 'cible_adhesions', 'cible_lyde_cash'].includes(key) ? '1' : '0.01'} className={input + ' mt-1'} value={values[key]} onChange={event => setValues({ ...values, [key]: event.target.value })}/></label>)}</div></section><label className="block text-sm font-medium">Description · facultative<textarea className={input + ' mt-1 min-h-24'} value={form.description} onChange={event => setForm({ ...form, description: event.target.value })}/></label>{model && <p className="rounded-xl bg-amber-50 p-4 text-xs leading-5 text-amber-900">L’édition remplace entièrement la configuration et crée une nouvelle version. Elle ne modifie pas rétroactivement les objectifs déjà générés ou personnalisés.</p>}{error && <p role="alert" className="rounded-xl bg-red-50 p-4 text-sm text-red-800">{error}</p>}<button className={button + ' !border-blue-700 !bg-blue-700 !text-white'}>{busy ? 'Enregistrement…' : model ? 'Enregistrer la nouvelle version' : 'Créer et appliquer le modèle'}</button></fieldset></form></dialog>
}

function ApplicationDialog({ model, agency, close, done }: { model: ObjectiveModel; agency: string; close: () => void; done: (message: string) => void | Promise<void> }) {
  const defaultEnd = objectivePeriod('mensuel', todayLome())!.fin
  const [until, setUntil] = useState(model.date_fin && model.date_fin < defaultEnd ? model.date_fin : defaultEnd)
  const [preview, setPreview] = useState<PreviewResult | null>(null), [busy, setBusy] = useState(false), [error, setError] = useState('')
  const dialog = useRef<HTMLDialogElement>(null), lock = useRef(false)
  const calculate = useCallback(async () => { if (!validDate(until)) return; setBusy(true); setError(''); setPreview(null); try { const response = await supabase.rpc('apercu_application_modele', { p_modele_id: model.id, p_jusqua: until }); setPreview(assertRpc<PreviewResult>(response.data, response.error)) } catch (cause) { setError(cause instanceof Error ? cause.message : 'Aperçu indisponible.') } finally { setBusy(false) } }, [model.id, until])
  useEffect(() => { const element = dialog.current, overflow = document.body.style.overflow; element?.showModal(); document.body.style.overflow = 'hidden'; return () => { element?.close(); document.body.style.overflow = overflow } }, [])
  useEffect(() => { const timer = setTimeout(() => void calculate(), 0); return () => clearTimeout(timer) }, [calculate])
  async function apply() { if (lock.current || !preview?.autorise) return; lock.current = true; setBusy(true); setError(''); try { const response = await supabase.rpc('admin_appliquer_modele', { p_modele_id: model.id, p_jusqua: until }); const result = assertRpc<ApplyResult>(response.data, response.error); await done(`Application terminée · ${formatNumber(result.objectifs_crees)} objectif(s) créé(s) pour ${formatNumber(result.agents)} collaborateur(s).`) } catch (cause) { setError(cause instanceof Error ? cause.message : 'Application impossible.') } finally { lock.current = false; setBusy(false) } }
  return <dialog ref={dialog} aria-labelledby="model-application-title" onCancel={event => { event.preventDefault(); if (!busy) close() }} className="m-auto w-[calc(100%-2rem)] max-w-2xl rounded-3xl bg-white p-0 text-slate-900 shadow-2xl backdrop:bg-slate-950/60"><header className="flex items-start justify-between gap-4 border-b p-5 sm:p-6"><div><p className="text-xs font-bold uppercase tracking-widest text-blue-700">Simulation avant écriture</p><h2 id="model-application-title" className="mt-2 text-xl font-bold">{model.titre}</h2><p className="mt-1 text-sm text-slate-500">{agency} · {frequencyLabel(model.type_periodicite)}</p></div><button className={button} disabled={busy} onClick={close}>Fermer</button></header><div className="space-y-5 p-5 sm:p-6"><label className="block text-sm font-medium">Générer les périodes jusqu’au<input type="date" className={input + ' mt-1'} value={until} min={todayLome()} max={`${Number(todayLome().slice(0, 4)) + 1}-12-31`} onChange={event => { setUntil(event.target.value); setPreview(null) }}/></label><button className={button} disabled={busy || !validDate(until)} onClick={() => void calculate()}><Eye size={15}/>{busy ? 'Calcul…' : 'Recalculer l’aperçu'}</button>{error && <p role="alert" className="rounded-xl bg-red-50 p-4 text-sm text-red-800">{error}</p>}{preview && <><div className="grid gap-3 sm:grid-cols-3"><PreviewCard label="Collaborateurs actifs" value={preview.agents}/><PreviewCard label="Périodes" value={preview.periodes}/><PreviewCard label="Combinaisons examinées" value={preview.combinaisons}/></div><p className="text-xs text-slate-500">Fenêtre effective : {preview.date_debut_effective ? formatDate(preview.date_debut_effective) : 'aucune'} {preview.date_fin_effective ? `→ ${formatDate(preview.date_fin_effective)}` : ''}. Les objectifs manuels ou personnalisés existants ne sont jamais écrasés.</p>{!preview.autorise && <p className="rounded-xl bg-amber-50 p-4 text-sm text-amber-900">Volume supérieur au plafond de {formatNumber(preview.plafond)}. Réduisez la date de fin.</p>}<button className={button + ' !border-blue-700 !bg-blue-700 !text-white'} disabled={busy || !preview.autorise} onClick={() => void apply()}><Sparkles size={16}/>Appliquer le modèle</button></>}</div></dialog>
}

function PreviewCard({ label, value }: { label: string; value: number }) {
  return <div className="rounded-2xl border border-slate-200 bg-slate-50 p-4"><p className="text-xs text-slate-500">{label}</p><p className="mt-2 text-xl font-bold tabular-nums">{formatNumber(value)}</p></div>
}
