'use client'
import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { supabase, getAccessTokenSafely } from '@/lib/supabase'
import { fetchAllRows } from '@/lib/supabase-pagination'
import { assertRpc, formatNumber, todayLome, validDate } from '@/lib/agent-reporting'
import { networkPanel as panel, networkInput as input, networkButton as button } from './network-ui'

// Indicateurs mensuels saisis par zone (mapping validé — cf. PERCOM-OBJECTIFS-ZONES-MODELE).
const ZONE_TARGETS = [
  ['cible_montant_smart', 'Collecte', true],
  ['cible_commissions', 'Commission', true],
  ['cible_adhesions', 'Adhésion Tontine', false],
  ['cible_reactivations_nb', 'Réactivation', false],
  ['cible_comptes_dat', 'Ouverture de compte', false],
  ['cible_depot_pe', 'Plan Épargne', true],
  ['cible_assurances_nb', 'Assurances', false],
] as const

type Agency = { id: string; nom: string; actif: boolean }
type Zone = { id: string; nom: string; numero: number; actif: boolean }
type ZoneGoal = { id: string; zone_id: string; date_debut: string; date_fin: string; statut: string; titre: string | null; [k: string]: unknown }
const SCALES = [['mensuel', 'Mensuel', 1], ['journalier', 'Journalier (÷20)', 1 / 20], ['annuel', 'Annuel (×12)', 12]] as const

export default function ZoneObjectives({ agencies, admin = false, fixedAgencyId }: { agencies: Agency[]; admin?: boolean; fixedAgencyId?: string }) {
  const [agency, setAgency] = useState(fixedAgencyId || '')
  const [zones, setZones] = useState<Zone[]>([])
  const [goals, setGoals] = useState<Record<string, ZoneGoal>>({})
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [scale, setScale] = useState<typeof SCALES[number][0]>('mensuel')
  const [edit, setEdit] = useState<Zone | null>(null)
  const [importing, setImporting] = useState(false)
  const sequence = useRef(0)

  const load = useCallback(async () => {
    if (!agency) { setZones([]); setGoals({}); return }
    const id = ++sequence.current
    setBusy(true); setError('')
    try {
      const z = await fetchAllRows<Zone>((from, to) => supabase.from('zones').select('id,nom,numero,actif').eq('agence_id', agency).eq('actif', true).order('numero').range(from, to))
      if (z.error) throw new Error('Zones indisponibles.')
      const zoneIds = (z.data || []).map(x => x.id)
      const g = zoneIds.length ? await fetchAllRows<ZoneGoal>((from, to) => supabase.from('objectifs_zones').select('*').in('zone_id', zoneIds).eq('statut', 'actif').order('date_debut', { ascending: false }).range(from, to)) : { data: [], error: null }
      if (g.error) throw new Error('Objectifs de zone indisponibles.')
      if (id !== sequence.current) return
      const map: Record<string, ZoneGoal> = {}
      for (const row of g.data || []) if (!map[row.zone_id]) map[row.zone_id] = row // le plus récent (tri DESC) par zone
      setZones(z.data || []); setGoals(map)
    } catch (e) { if (id === sequence.current) setError((e as Error).message) }
    finally { if (id === sequence.current) setBusy(false) }
  }, [agency])
  const cancel = useCallback(() => { sequence.current++ }, [])
  useEffect(() => { const t = setTimeout(() => void load(), 0); return () => { clearTimeout(t); cancel() } }, [load, cancel])

  const factor = SCALES.find(s => s[0] === scale)![2]
  const value = (g: ZoneGoal | undefined, key: string) => g ? Number(g[key] ?? 0) * factor : null
  const totals = Object.fromEntries(ZONE_TARGETS.map(([key]) => [key, zones.reduce((s, z) => s + Number(goals[z.id]?.[key] ?? 0), 0) * factor]))
  const covered = zones.filter(z => goals[z.id]).length

  return <div className="space-y-5">
    <section className={panel}>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-xl font-bold">Objectifs par zone</h2>
          <p className="mt-2 text-sm text-slate-500">Cibles <strong>mensuelles</strong> par zone. Le total de l’agence est la somme de ses zones. Journalier = mensuel ÷ 20 ; annuel = mensuel × 12.</p>
        </div>
        {admin && !fixedAgencyId && <button className={button} onClick={() => setImporting(true)}>Importer un fichier Excel</button>}
      </div>
      <div className="mt-5 grid gap-3 sm:grid-cols-3">
        {!fixedAgencyId && <label className="text-xs text-slate-500">Agence
          <select aria-label="Agence" className={input + ' mt-1'} value={agency} onChange={e => setAgency(e.target.value)}>
            <option value="">Choisir une agence…</option>
            {agencies.map(a => <option key={a.id} value={a.id}>{a.nom}{a.actif ? '' : ' · inactive'}</option>)}
          </select>
        </label>}
        <label className="text-xs text-slate-500">Échelle d’affichage
          <select aria-label="Échelle" className={input + ' mt-1'} value={scale} onChange={e => setScale(e.target.value as typeof scale)}>
            {SCALES.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
          </select>
        </label>
      </div>
    </section>

    {busy && <p role="status" className="py-6 text-sm text-slate-500">Chargement…</p>}
    {error && <div role="alert" className="rounded-xl bg-red-50 p-4 text-sm text-red-800"><p>{error}</p><button className={button + ' mt-3'} onClick={() => void load()}>Réessayer</button></div>}

    {agency && !busy && !error && <section className={panel + ' min-w-0'}>
      <p className="mb-4 text-xs text-slate-500">{covered}/{zones.length} zone(s) avec objectif · Affichage : {SCALES.find(s => s[0] === scale)![1]}</p>
      <div className="overflow-x-auto">
        <table className="w-full text-left text-sm">
          <thead><tr>
            <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">Zone</th>
            <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">Validité</th>
            {ZONE_TARGETS.map(([key, label, money]) => <th key={key} className="whitespace-nowrap border-b px-3 py-3 text-right text-xs font-semibold text-slate-500">{label}{money ? ' (F)' : ''}</th>)}
            <th className="border-b px-3 py-3 text-xs font-semibold text-slate-500">Action</th>
          </tr></thead>
          <tbody>
            {zones.map(z => { const g = goals[z.id]; return <tr key={z.id} className="border-b border-slate-100 hover:bg-slate-50">
              <td className="px-3 py-3"><strong>{z.nom}</strong><span className="ml-1 text-xs text-slate-400">#{z.numero}</span></td>
              <td className="whitespace-nowrap px-3 py-3 text-xs text-slate-500">{g ? `${g.date_debut} → ${g.date_fin}` : <span className="text-amber-700">Sans objectif</span>}</td>
              {ZONE_TARGETS.map(([key]) => { const v = value(g, key); return <td key={key} className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{v === null ? '—' : formatNumber(v)}</td> })}
              <td className="px-3 py-3"><button className="whitespace-nowrap font-semibold text-blue-700" onClick={() => setEdit(z)}>{g ? 'Modifier' : 'Définir'}</button></td>
            </tr> })}
            {zones.length === 0 && <tr><td colSpan={ZONE_TARGETS.length + 3} className="px-3 py-6 text-sm text-slate-500">Aucune zone active dans cette agence.</td></tr>}
          </tbody>
          {zones.length > 0 && <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
            <td className="px-3 py-3">Total agence</td><td className="px-3 py-3" />
            {ZONE_TARGETS.map(([key]) => <td key={key} className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{formatNumber(totals[key])}</td>)}
            <td className="px-3 py-3" />
          </tr></tfoot>}
        </table>
      </div>
      <p className="mt-4 text-xs text-slate-500">L’objectif d’un agent est la somme des objectifs des zones qui lui sont affectées. L’affectation agent↔zone se gère dans l’Administration.</p>
    </section>}

    {edit && <ZoneGoalEditor zone={edit} agencyActive={agencies.find(a => a.id === agency)?.actif ?? true} existing={goals[edit.id]} admin={admin} close={() => setEdit(null)} done={() => { setEdit(null); void load() }} />}
    {importing && <ImportZonesDialog close={() => setImporting(false)} done={() => void load()} />}
  </div>
}

type Preview = { ok: true; dryRun: true; a_creer: number; non_mappes: number; matched: { agence?: string; numero?: number }[]; unmatched: { agence: string; zone: string; motif: string }[] }
type Applied = { ok: true; dryRun: false; cree: number; ignore: number; erreurs: { agence?: string; numero?: number; erreur: string }[]; non_mappes: number }
function ImportZonesDialog({ close, done }: { close: () => void; done: () => void }) {
  const year = todayLome().slice(0, 4)
  const [file, setFile] = useState<File | null>(null)
  const [debut, setDebut] = useState(`${year}-01-01`)
  const [fin, setFin] = useState(`${year}-12-31`)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [preview, setPreview] = useState<Preview | null>(null)
  const [result, setResult] = useState<Applied | null>(null)
  const dialog = useRef<HTMLDialogElement>(null)
  const lock = useRef(false)
  useEffect(() => { dialog.current?.showModal() }, [])

  async function send(dryRun: boolean) {
    if (lock.current || !file) return
    lock.current = true; setBusy(true); setError('')
    try {
      const bytes = new Uint8Array(await file.arrayBuffer())
      let binary = ''; for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i])
      const token = await getAccessTokenSafely()
      if (!token) throw new Error('Reconnectez-vous.')
      const r = await fetch('/api/admin/import-zones', { method: 'POST', headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }, body: JSON.stringify({ callerToken: token, fileBase64: btoa(binary), debut, fin, dryRun }) })
      const data = await r.json()
      if (!r.ok || !data.ok) throw new Error(data.error || 'Import impossible.')
      if (dryRun) { setPreview(data); setResult(null) } else { setResult(data); setPreview(null); done() }
    } catch (e) { setError((e as Error).message) } finally { lock.current = false; setBusy(false) }
  }

  return <dialog ref={dialog} aria-labelledby="import-title" onCancel={e => { e.preventDefault(); if (!busy) close() }} className="m-auto max-h-[90vh] w-[calc(100%-2rem)] max-w-2xl overflow-auto rounded-2xl bg-white p-6 text-slate-900 backdrop:bg-slate-950/60">
    <div className="mb-5 flex items-center justify-between">
      <h2 id="import-title" className="text-xl font-bold">Importer les objectifs de zone</h2>
      <button type="button" disabled={busy} className={button} onClick={close}>Fermer</button>
    </div>
    <fieldset disabled={busy} className="space-y-4">
      <p className="text-sm text-slate-500">Classeur « OBJECTIF AGENTS COMM ». Chaque ligne Agence + « Zone N » est mappée à la zone PERCOM (nom d’agence + numéro) ; les cibles sont agrégées par zone.</p>
      <label className="block text-sm">Fichier Excel (.xlsx)<input type="file" accept=".xlsx" className={input} onChange={e => { setFile(e.target.files?.[0] || null); setPreview(null); setResult(null) }} /></label>
      <div className="grid gap-4 sm:grid-cols-2">
        <label className="text-sm">Validité · début<input type="date" className={input} value={debut} onChange={e => setDebut(e.target.value)} /></label>
        <label className="text-sm">Validité · fin<input type="date" className={input} value={fin} onChange={e => setFin(e.target.value)} /></label>
      </div>
      <div className="flex flex-wrap gap-2">
        <button type="button" className={button} disabled={busy || !file} onClick={() => void send(true)}>{busy ? 'Analyse…' : 'Prévisualiser'}</button>
        <button type="button" className={button + ' !bg-blue-700 !text-white'} disabled={busy || !file || !preview} onClick={() => void send(false)}>{busy ? 'Import…' : 'Importer'}</button>
      </div>
      {error && <p role="alert" className="text-red-700">{error}</p>}
      {preview && <div className="rounded-xl border p-4 text-sm">
        <p><strong>{preview.a_creer}</strong> zone(s) à créer · <strong className={preview.non_mappes ? 'text-amber-700' : ''}>{preview.non_mappes}</strong> ligne(s) non mappée(s).</p>
        {preview.unmatched.length > 0 && <div className="mt-3"><p className="text-xs font-semibold text-amber-700">Non mappées :</p><ul className="mt-1 max-h-40 overflow-auto text-xs text-slate-600">{preview.unmatched.map((u, i) => <li key={i}>{u.agence} · {u.zone} — {u.motif}</li>)}</ul></div>}
        <p className="mt-3 text-xs text-slate-500">Cliquez « Importer » pour créer les objectifs des zones mappées sur la période de validité.</p>
      </div>}
      {result && <div className="rounded-xl bg-emerald-50 p-4 text-sm text-emerald-900">
        <p><strong>{result.cree}</strong> objectif(s) créé(s) · {result.ignore} déjà présent(s) ignoré(s) · {result.non_mappes} non mappée(s).</p>
        {result.erreurs.length > 0 && <ul className="mt-2 max-h-40 overflow-auto text-xs text-red-700">{result.erreurs.map((e, i) => <li key={i}>{e.agence} #{e.numero} — {e.erreur}</li>)}</ul>}
      </div>}
    </fieldset>
  </dialog>
}

function ZoneGoalEditor({ zone, existing, close, done }: { zone: Zone; existing?: ZoneGoal; agencyActive?: boolean; admin?: boolean; close: () => void; done: () => void }) {
  const year = todayLome().slice(0, 4)
  const [debut, setDebut] = useState(existing?.date_debut || `${year}-01-01`)
  const [fin, setFin] = useState(existing?.date_fin || `${year}-12-31`)
  const [titre, setTitre] = useState(existing?.titre || '')
  const [values, setValues] = useState<Record<string, string>>(() => Object.fromEntries(ZONE_TARGETS.map(([k]) => [k, String(existing?.[k] ?? 0)])))
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const dialog = useRef<HTMLDialogElement>(null)
  const lock = useRef(false)
  useEffect(() => { dialog.current?.showModal() }, [])

  async function save(e: FormEvent) {
    e.preventDefault(); if (lock.current) return
    if (!validDate(debut) || !validDate(fin) || debut > fin) { setError('Période de validité invalide.'); return }
    if (Object.values(values).some(v => !Number.isFinite(Number(v)) || Number(v) < 0)) { setError('Cibles invalides.'); return }
    lock.current = true; setBusy(true); setError('')
    try {
      const payload = Object.fromEntries(ZONE_TARGETS.map(([k]) => [k, Number(values[k] || 0)]))
      const r = await supabase.rpc('objectifs_zone_definir', { p_zone_id: zone.id, p_date_debut: debut, p_date_fin: fin, p_cibles: payload, p_titre: titre.trim() || null, p_id: existing?.id ?? null })
      assertRpc(r.data, r.error); done()
    } catch (e) { setError((e as Error).message) } finally { lock.current = false; setBusy(false) }
  }
  async function remove() {
    if (!existing || lock.current) return
    if (!window.confirm(`Supprimer l’objectif de la zone « ${zone.nom} » ?`)) return
    lock.current = true; setBusy(true); setError('')
    try { const r = await supabase.rpc('objectifs_zone_supprimer', { p_id: existing.id }); assertRpc(r.data, r.error); done() }
    catch (e) { setError((e as Error).message) } finally { lock.current = false; setBusy(false) }
  }

  return <dialog ref={dialog} aria-labelledby="zone-goal-title" onCancel={e => { e.preventDefault(); if (!busy) close() }} className="m-auto max-h-[90vh] w-[calc(100%-2rem)] max-w-2xl overflow-auto rounded-2xl bg-white p-6 text-slate-900 backdrop:bg-slate-950/60">
    <form onSubmit={save}>
      <div className="mb-5 flex items-center justify-between">
        <h2 id="zone-goal-title" className="text-xl font-bold">{existing ? 'Modifier' : 'Définir'} · {zone.nom}</h2>
        <button type="button" disabled={busy} className={button} onClick={close}>Fermer</button>
      </div>
      <fieldset disabled={busy} className="space-y-4">
        <label className="block text-sm">Titre (facultatif)<input className={input} value={titre} onChange={e => setTitre(e.target.value)} /></label>
        <div className="grid gap-4 sm:grid-cols-2">
          <label className="text-sm">Début de validité<input required type="date" className={input} value={debut} onChange={e => setDebut(e.target.value)} /></label>
          <label className="text-sm">Fin de validité<input required type="date" className={input} value={fin} onChange={e => setFin(e.target.value)} /></label>
        </div>
        <p className="text-xs text-slate-500">Cibles <strong>mensuelles</strong> (FCFA pour les montants). Une cible à zéro n’est pas suivie.</p>
        <div className="grid gap-4 sm:grid-cols-2">
          {ZONE_TARGETS.map(([key, label, money]) => <label key={key} className="text-xs">{label}{money ? ' (F)' : ''}
            <input type="number" min="0" step={money ? '0.01' : '1'} className={input} value={values[key]} onChange={e => setValues({ ...values, [key]: e.target.value })} />
          </label>)}
        </div>
        {error && <p role="alert" className="text-red-700">{error}</p>}
        <div className="flex flex-wrap gap-2">
          <button className={button + ' !bg-blue-700 !text-white'}>{busy ? 'Enregistrement…' : 'Enregistrer'}</button>
          {existing && <button type="button" className={button + ' text-red-700'} disabled={busy} onClick={() => void remove()}>Supprimer</button>}
        </div>
      </fieldset>
    </form>
  </dialog>
}
