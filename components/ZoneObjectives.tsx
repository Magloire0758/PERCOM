'use client'
import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { supabase, getAccessTokenSafely } from '@/lib/supabase'
import { fetchAllRows } from '@/lib/supabase-pagination'
import { assertRpc, formatNumber, todayLome, validDate } from '@/lib/agent-reporting'
import { networkPanel as panel, networkInput as input, networkButton as button } from './network-ui'
import { EtatBadge } from './ZoneDashboard'
import ZoneAssignmentHistoryDialog from './ZoneAssignmentHistory'

// Indicateurs mensuels saisis par zone (mapping validé — cf. PERCOM-OBJECTIFS-ZONES-MODELE).
const ZONE_TARGETS = [
  ['cible_montant_smart', 'Collecté', true],
  ['cible_commissions', 'Commission', true],
  ['cible_adhesions', 'Adhésion Tontine', false],
  ['cible_reactivations_nb', 'Réactivation', false],
  ['cible_comptes_dat', 'Ouverture de compte', false],
  ['cible_depot_pe', 'Plan Épargne', true],
  ['cible_assurances_nb', 'Assurances', false],
] as const

type Agency = { id: string; nom: string; actif: boolean }
type Zone = { id: string; nom: string; numero: number; actif: boolean }
type ZoneGoal = { id: string; zone_id: string; date_debut: string; date_fin: string; statut: string; titre: string | null; origine?: string | null; created_at?: string; [k: string]: unknown }
type Journal = { id: number; objectif_id: string; action: 'creation' | 'modification' | 'suppression'; motif: string | null; avant: Record<string, unknown> | null; apres: Record<string, unknown> | null; auteur: string | null; created_at: string }
const SCALES = [['mensuel', 'Mensuel', 1], ['journalier', 'Journalier (÷20)', 1 / 20], ['annuel', 'Annuel (×12)', 12]] as const

const frDate = (iso: string) => iso ? new Date(iso.slice(0, 10) + 'T12:00:00').toLocaleDateString('fr-FR', { day: '2-digit', month: 'short', year: 'numeric' }) : '—'
const enVigueur = (g: ZoneGoal, ref: string) => g.statut === 'actif' && g.date_debut <= ref && g.date_fin >= ref
function premierDuMoisSuivant(ref: string) {
  const [y, m] = ref.split('-').map(Number)
  return m === 12 ? `${y + 1}-01-01` : `${y}-${String(m + 1).padStart(2, '0')}-01`
}

export default function ZoneObjectives({ agencies, admin = false, fixedAgencyId }: { agencies: Agency[]; admin?: boolean; fixedAgencyId?: string }) {
  const [agency, setAgency] = useState(fixedAgencyId || '')
  const [toutesZones, setZones] = useState<Zone[]>([])
  const [etat, setEtat] = useState<'actives' | 'inactives' | 'toutes'>('actives')
  const [affectations, setAffectations] = useState<Zone | null>(null)
  const [versions, setVersions] = useState<Record<string, ZoneGoal[]>>({})
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [scale, setScale] = useState<typeof SCALES[number][0]>('mensuel')
  const [reference, setReference] = useState(todayLome())
  const [edit, setEdit] = useState<{ zone: Zone; mode: 'version' | 'corriger' } | null>(null)
  const [history, setHistory] = useState<Zone | null>(null)
  const [selection, setSelection] = useState<Set<string>>(new Set())
  const [bulk, setBulk] = useState(false)
  const [importing, setImporting] = useState(false)
  const sequence = useRef(0)

  const load = useCallback(async () => {
    if (!agency) { setZones([]); setVersions({}); return }
    const id = ++sequence.current
    setBusy(true); setError('')
    try {
      const z = await fetchAllRows<Zone>((from, to) => supabase.from('zones').select('id,nom,numero,actif').eq('agence_id', agency).order('numero').range(from, to))
      if (z.error) throw new Error('Zones indisponibles.')
      const zoneIds = (z.data || []).map(x => x.id)
      const g = zoneIds.length ? await fetchAllRows<ZoneGoal>((from, to) => supabase.from('objectifs_zones').select('*').in('zone_id', zoneIds).neq('statut', 'supprime').order('date_debut', { ascending: false }).range(from, to)) : { data: [], error: null }
      if (g.error) throw new Error('Objectifs de zone indisponibles.')
      if (id !== sequence.current) return
      const map: Record<string, ZoneGoal[]> = {}
      for (const row of g.data || []) (map[row.zone_id] ||= []).push(row) // versions, la plus récente d'abord
      setZones(z.data || []); setVersions(map)
      setSelection(prev => new Set([...prev].filter(zid => zoneIds.includes(zid))))
    } catch (e) { if (id === sequence.current) setError((e as Error).message) }
    finally { if (id === sequence.current) setBusy(false) }
  }, [agency])
  const cancel = useCallback(() => { sequence.current++ }, [])
  useEffect(() => { const t = setTimeout(() => void load(), 0); return () => { clearTimeout(t); cancel() } }, [load, cancel])

  const ref = validDate(reference) ? reference : todayLome()
  // Retours RI : les zones inactives restent consultables (historique de leurs objectifs).
  const zones = etat === 'toutes' ? toutesZones : toutesZones.filter(z => z.actif === (etat === 'actives'))
  const nbInactives = toutesZones.filter(z => !z.actif).length
  const current = (zoneId: string) => (versions[zoneId] || []).find(g => enVigueur(g, ref))
  const factor = SCALES.find(s => s[0] === scale)![2]
  const value = (g: ZoneGoal | undefined, key: string) => g ? Number(g[key] ?? 0) * factor : null
  const totals = Object.fromEntries(ZONE_TARGETS.map(([key]) => [key, zones.reduce((s, z) => s + Number(current(z.id)?.[key] ?? 0), 0) * factor]))
  const covered = zones.filter(z => current(z.id)).length
  const toutCoche = zones.length > 0 && zones.every(z => selection.has(z.id))
  const cocher = (id: string) => setSelection(prev => { const next = new Set(prev); if (next.has(id)) next.delete(id); else next.add(id); return next })

  return <div className="space-y-5">
    <section className={panel}>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-xl font-bold">Objectifs par zone</h2>
          <p className="mt-2 text-sm text-slate-500">Cibles <strong>mensuelles</strong> par zone. Le total de l’agence est la somme de ses zones. Journalier = mensuel ÷ 20 ; annuel = mensuel × 12.</p>
        </div>
        {admin && !fixedAgencyId && <button className={button} onClick={() => setImporting(true)}>Importer un fichier Excel</button>}
      </div>
      <div className="mt-5 grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        {!fixedAgencyId && <label className="text-sm font-medium text-slate-600">Agence
          <select aria-label="Agence" className={input + ' mt-1'} value={agency} onChange={e => setAgency(e.target.value)}>
            <option value="">Choisir une agence…</option>
            {agencies.map(a => <option key={a.id} value={a.id}>{a.nom}{a.actif ? '' : ' · inactive'}</option>)}
          </select>
        </label>}
        <label className="text-sm font-medium text-slate-600">Objectifs en vigueur au
          <input aria-label="Objectifs en vigueur au" type="date" className={input + ' mt-1'} value={reference} onChange={e => setReference(e.target.value)} />
        </label>
        <label className="text-sm font-medium text-slate-600">Échelle d’affichage
          <select aria-label="Échelle" className={input + ' mt-1'} value={scale} onChange={e => setScale(e.target.value as typeof scale)}>
            {SCALES.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
          </select>
        </label>
        <label className="text-sm font-medium text-slate-600">État des zones
          <select aria-label="État des zones" className={input + ' mt-1'} value={etat} onChange={e => { setEtat(e.target.value as typeof etat); setSelection(new Set()) }}>
            <option value="actives">Actives</option><option value="inactives">Inactives{nbInactives ? ` (${nbInactives})` : ''}</option><option value="toutes">Toutes</option>
          </select>
        </label>
      </div>
    </section>

    {busy && <p role="status" className="py-6 text-sm text-slate-500">Chargement…</p>}
    {error && <div role="alert" className="rounded-xl bg-red-50 p-4 text-sm text-red-800"><p>{error}</p><button className={button + ' mt-3'} onClick={() => void load()}>Réessayer</button></div>}

    {agency && !busy && !error && <section className={panel + ' min-w-0'}>
      <div className="mb-4 flex flex-wrap items-center justify-between gap-3">
        <p className="text-xs text-slate-500">{covered}/{zones.length} zone(s) avec un objectif en vigueur au {frDate(ref)} · Affichage : {SCALES.find(s => s[0] === scale)![1]}</p>
        {zones.length > 1 && <button className={button + (selection.size ? ' !bg-blue-700 !text-white' : '')} disabled={!selection.size} onClick={() => setBulk(true)}>
          {selection.size ? `Nouvel objectif pour ${selection.size} zone(s)` : 'Cochez des zones pour les traiter ensemble'}
        </button>}
      </div>
      <div className="overflow-x-auto">
        <table className="w-full text-left text-sm">
          <thead><tr>
            <th className="w-8 border-b px-3 py-3"><input type="checkbox" aria-label="Sélectionner toutes les zones" checked={toutCoche} onChange={() => setSelection(toutCoche ? new Set() : new Set(zones.map(z => z.id)))} /></th>
            <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">Zone</th>
            <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">État</th>
            <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">En vigueur</th>
            {ZONE_TARGETS.map(([key, label, money]) => <th key={key} className="whitespace-nowrap border-b px-3 py-3 text-right text-xs font-semibold text-slate-500">{label}{money ? ' (F)' : ''}</th>)}
            <th className="border-b px-3 py-3 text-xs font-semibold text-slate-500">Actions</th>
          </tr></thead>
          <tbody>
            {zones.map(z => { const g = current(z.id); const n = (versions[z.id] || []).length; return <tr key={z.id} className={'border-b border-slate-100 hover:bg-slate-50' + (selection.has(z.id) ? ' bg-blue-50/60' : '')}>
              <td className="px-3 py-3"><input type="checkbox" aria-label={`Sélectionner ${z.nom}`} checked={selection.has(z.id)} onChange={() => cocher(z.id)} /></td>
              <td className="px-3 py-3"><strong>{z.nom}</strong><span className="ml-1 text-xs text-slate-400">#{z.numero}</span></td>
              <td className="px-3 py-3"><EtatBadge actif={z.actif} /></td>
              <td className="whitespace-nowrap px-3 py-3 text-xs text-slate-500">{g ? `${frDate(g.date_debut)} → ${frDate(g.date_fin)}` : <span className="text-amber-700">Sans objectif</span>}</td>
              {ZONE_TARGETS.map(([key]) => { const v = value(g, key); return <td key={key} className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{v === null ? '—' : formatNumber(v)}</td> })}
              <td className="px-3 py-3"><div className="flex flex-wrap gap-x-3 gap-y-1 text-xs font-semibold">
                <button className="whitespace-nowrap text-blue-700" onClick={() => setEdit({ zone: z, mode: 'version' })}>Nouvel objectif</button>
                {g && <button className="whitespace-nowrap text-slate-600" onClick={() => setEdit({ zone: z, mode: 'corriger' })}>Corriger</button>}
                {n > 0 && <button className="whitespace-nowrap text-slate-600" onClick={() => setHistory(z)}>Historique ({n})</button>}
                <button className="whitespace-nowrap text-slate-600" onClick={() => setAffectations(z)}>Affectations</button>
              </div></td>
            </tr> })}
            {zones.length === 0 && <tr><td colSpan={ZONE_TARGETS.length + 5} className="px-3 py-6 text-sm text-slate-500">{etat === 'inactives' ? 'Aucune zone inactive dans cette agence.' : etat === 'actives' ? 'Aucune zone active dans cette agence.' : 'Aucune zone dans cette agence.'}</td></tr>}
          </tbody>
          {zones.length > 0 && <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
            <td className="px-3 py-3" /><td className="px-3 py-3">{etat === 'actives' ? 'Total agence' : 'Total des zones affichées'}</td><td className="px-3 py-3" /><td className="px-3 py-3" />
            {ZONE_TARGETS.map(([key]) => <td key={key} className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{formatNumber(totals[key])}</td>)}
            <td className="px-3 py-3" />
          </tr></tfoot>}
        </table>
      </div>
      <p className="mt-4 text-xs text-slate-500">« Nouvel objectif » s’applique à partir d’une date d’effet : l’objectif précédent est clôturé la veille et reste dans l’historique, afin que les réalisations passées restent comparées aux objectifs de leur période. « Corriger » sert uniquement à rectifier une erreur de saisie (la modification est tracée). Pas d’objectif individuel : la contribution de chaque collaborateur à sa zone se lit dans le tableau de bord.</p>
    </section>}

    {edit && <ZoneGoalEditor key={edit.zone.id + edit.mode} zone={edit.zone} mode={edit.mode} reference={ref} existing={current(edit.zone.id)} close={() => setEdit(null)} done={() => { setEdit(null); void load() }} />}
    {bulk && <BulkGoalEditor zones={zones.filter(z => selection.has(z.id))} reference={ref} current={current} close={() => setBulk(false)} done={() => { setBulk(false); setSelection(new Set()); void load() }} />}
    {history && <ZoneGoalHistory zone={history} versions={versions[history.id] || []} reference={ref} close={() => setHistory(null)} />}
    {affectations && <ZoneAssignmentHistoryDialog titre={`Affectations · ${affectations.nom} #${affectations.numero}`} filtre={{ zoneId: affectations.id }} vue="zone" close={() => setAffectations(null)} />}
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

function ZoneGoalEditor({ zone, mode, reference, existing, close, done }: { zone: Zone; mode: 'version' | 'corriger'; reference: string; existing?: ZoneGoal; close: () => void; done: () => void }) {
  const corriger = mode === 'corriger' && !!existing
  // Nouvel objectif : par défaut au 1er du mois suivant s'il en existe un en vigueur, sinon au 1er du mois de référence.
  const [debut, setDebut] = useState(corriger ? existing!.date_debut : existing ? premierDuMoisSuivant(reference) : reference.slice(0, 7) + '-01')
  const [fin, setFin] = useState(corriger ? existing!.date_fin : '')
  const [titre, setTitre] = useState(corriger ? existing!.titre || '' : '')
  const [values, setValues] = useState<Record<string, string>>(() => Object.fromEntries(ZONE_TARGETS.map(([k]) => [k, String(existing?.[k] ?? 0)])))
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const dialog = useRef<HTMLDialogElement>(null)
  const lock = useRef(false)
  useEffect(() => { dialog.current?.showModal() }, [])

  async function save(e: FormEvent) {
    e.preventDefault(); if (lock.current) return
    if (!validDate(debut) || (fin && (!validDate(fin) || debut > fin)) || (corriger && !fin)) { setError(corriger ? 'Période de validité invalide.' : 'Date d’effet ou date de fin invalide.'); return }
    if (Object.values(values).some(v => !Number.isFinite(Number(v)) || Number(v) < 0)) { setError('Cibles invalides.'); return }
    lock.current = true; setBusy(true); setError('')
    try {
      const payload = Object.fromEntries(ZONE_TARGETS.map(([k]) => [k, Number(values[k] || 0)]))
      const r = corriger
        ? await supabase.rpc('objectifs_zone_definir', { p_zone_id: zone.id, p_date_debut: debut, p_date_fin: fin, p_cibles: payload, p_titre: titre.trim() || null, p_id: existing!.id })
        : await supabase.rpc('objectifs_zone_nouvelle_version', { p_zone_id: zone.id, p_date_effet: debut, p_cibles: payload, p_titre: titre.trim() || null, p_date_fin: fin || null })
      assertRpc(r.data, r.error); done()
    } catch (e) { setError((e as Error).message) } finally { lock.current = false; setBusy(false) }
  }
  async function remove() {
    if (!existing || lock.current) return
    if (!window.confirm(`Supprimer l’objectif de la zone « ${zone.nom} » (${frDate(existing.date_debut)} → ${frDate(existing.date_fin)}) ? Les réalisations de cette période n’auront plus d’objectif de référence.`)) return
    lock.current = true; setBusy(true); setError('')
    try { const r = await supabase.rpc('objectifs_zone_supprimer', { p_id: existing.id }); assertRpc(r.data, r.error); done() }
    catch (e) { setError((e as Error).message) } finally { lock.current = false; setBusy(false) }
  }

  return <dialog ref={dialog} aria-labelledby="zone-goal-title" onCancel={e => { e.preventDefault(); if (!busy) close() }} className="m-auto max-h-[90vh] w-[calc(100%-2rem)] max-w-2xl overflow-auto rounded-2xl bg-white p-6 text-slate-900 backdrop:bg-slate-950/60">
    <form onSubmit={save}>
      <div className="mb-5 flex items-center justify-between">
        <h2 id="zone-goal-title" className="text-xl font-bold">{corriger ? 'Corriger' : 'Nouvel objectif'} · {zone.nom} #{zone.numero}</h2>
        <button type="button" disabled={busy} className={button} onClick={close}>Fermer</button>
      </div>
      <fieldset disabled={busy} className="space-y-4">
        {corriger
          ? <p className="rounded-xl bg-amber-50 p-3 text-xs text-amber-900">Correction d’une erreur de saisie : les valeurs ci-dessous <strong>remplacent</strong> celles de l’objectif du {frDate(existing!.date_debut)} au {frDate(existing!.date_fin)}, y compris pour les réalisations déjà comparées. La modification est tracée dans l’historique. Pour un changement d’objectif décidé, utilisez plutôt « Nouvel objectif ».</p>
          : <p className="rounded-xl bg-blue-50 p-3 text-xs text-blue-900">{existing
            ? <>L’objectif en vigueur (depuis le {frDate(existing.date_debut)}) sera clôturé la veille de la date d’effet et conservé dans l’historique. Les réalisations antérieures restent comparées à l’ancien objectif.</>
            : <>Aucun objectif en vigueur pour cette zone au {frDate(reference)}. Le nouvel objectif s’applique à partir de la date d’effet.</>}</p>}
        <label className="block text-sm">Titre (facultatif)<input className={input} value={titre} onChange={e => setTitre(e.target.value)} /></label>
        <div className="grid gap-4 sm:grid-cols-2">
          <label className="text-sm">{corriger ? 'Début de validité' : 'Date d’effet'}<input required type="date" className={input} value={debut} onChange={e => setDebut(e.target.value)} /></label>
          <label className="text-sm">{corriger ? 'Fin de validité' : 'Fin (facultatif)'}<input required={corriger} type="date" className={input} value={fin} onChange={e => setFin(e.target.value)} />
            {!corriger && <span className="mt-1 block text-xs text-slate-500">Vide : jusqu’à la fin de l’objectif remplacé, sinon jusqu’au 31 décembre.</span>}
          </label>
        </div>
        <p className="text-xs text-slate-500">Cibles <strong>mensuelles</strong> (FCFA pour les montants). Une cible à zéro n’est pas suivie.{!corriger && existing && ' Valeurs pré-remplies avec l’objectif en vigueur.'}</p>
        <div className="grid gap-4 sm:grid-cols-2">
          {ZONE_TARGETS.map(([key, label, money]) => <label key={key} className="text-xs">{label}{money ? ' (F)' : ''}
            <input type="number" min="0" step={money ? '0.01' : '1'} className={input} value={values[key]} onChange={e => setValues({ ...values, [key]: e.target.value })} />
          </label>)}
        </div>
        {error && <p role="alert" className="text-red-700">{error}</p>}
        <div className="flex flex-wrap gap-2">
          <button className={button + ' !bg-blue-700 !text-white'}>{busy ? 'Enregistrement…' : corriger ? 'Enregistrer la correction' : 'Appliquer le nouvel objectif'}</button>
          {corriger && <button type="button" className={button + ' text-red-700'} disabled={busy} onClick={() => void remove()}>Supprimer</button>}
        </div>
      </fieldset>
    </form>
  </dialog>
}

const ACTIONS: Record<string, string> = {
  'creation:saisie': 'Création', 'creation:nouvelle_version': 'Nouvel objectif', 'creation:import': 'Import',
  'modification:correction': 'Correction', 'modification:cloture_version': 'Clôturé (remplacé)', 'suppression:': 'Suppression',
}
const libelleAction = (j: Journal) => ACTIONS[`${j.action}:${j.motif ?? ''}`] ?? (j.action === 'creation' ? 'Création' : j.action === 'suppression' ? 'Suppression' : 'Modification')
function changements(j: Journal) {
  if (j.action !== 'modification' || !j.avant || !j.apres) return []
  const out: string[] = []
  const av = j.avant, ap = j.apres
  if (av.date_debut !== ap.date_debut || av.date_fin !== ap.date_fin) out.push(`Période : ${frDate(String(av.date_debut))} → ${frDate(String(av.date_fin))} devient ${frDate(String(ap.date_debut))} → ${frDate(String(ap.date_fin))}`)
  for (const [key, label] of ZONE_TARGETS) if (Number(av[key] ?? 0) !== Number(ap[key] ?? 0)) out.push(`${label} : ${formatNumber(Number(av[key] ?? 0))} → ${formatNumber(Number(ap[key] ?? 0))}`)
  return out
}

function ZoneGoalHistory({ zone, versions, reference, close }: { zone: Zone; versions: ZoneGoal[]; reference: string; close: () => void }) {
  const [journal, setJournal] = useState<Journal[] | null>(null)
  const [auteurs, setAuteurs] = useState<Record<string, string>>({})
  const [journalError, setJournalError] = useState('')
  const dialog = useRef<HTMLDialogElement>(null)
  useEffect(() => { dialog.current?.showModal() }, [])
  useEffect(() => {
    let alive = true
    void (async () => {
      const r = await supabase.from('objectifs_zones_journal').select('id,objectif_id,action,motif,avant,apres,auteur,created_at').eq('zone_id', zone.id).order('created_at', { ascending: false }).limit(100)
      if (!alive) return
      if (r.error) { setJournalError('Journal des modifications indisponible.'); setJournal([]); return }
      const rows = (r.data || []) as Journal[]
      setJournal(rows)
      const ids = [...new Set(rows.map(j => j.auteur).filter((v): v is string => !!v))]
      if (ids.length) {
        const a = await supabase.from('agents').select('id,prenom,nom').in('id', ids)
        if (alive && !a.error) setAuteurs(Object.fromEntries((a.data || []).map((x: { id: string; prenom: string; nom: string }) => [x.id, `${x.prenom} ${x.nom}`])))
      }
    })()
    return () => { alive = false }
  }, [zone.id])

  const statut = (g: ZoneGoal) => g.statut !== 'actif' ? ['Suspendu', 'bg-slate-100 text-slate-600'] : g.date_fin < reference ? ['Passé', 'bg-slate-100 text-slate-600'] : g.date_debut > reference ? ['À venir', 'bg-amber-50 text-amber-800'] : ['En vigueur', 'bg-emerald-50 text-emerald-800']

  return <dialog ref={dialog} aria-labelledby="zone-history-title" onCancel={e => { e.preventDefault(); close() }} className="m-auto max-h-[90vh] w-[calc(100%-2rem)] max-w-5xl overflow-auto rounded-2xl bg-white p-6 text-slate-900 backdrop:bg-slate-950/60">
    <div className="mb-5 flex items-center justify-between">
      <h2 id="zone-history-title" className="text-xl font-bold">Historique des objectifs · {zone.nom} #{zone.numero}</h2>
      <button type="button" className={button} onClick={close}>Fermer</button>
    </div>
    <h3 className="text-sm font-bold">Objectifs successifs (cibles mensuelles)</h3>
    <div className="mt-2 overflow-x-auto">
      <table className="w-full text-left text-sm">
        <thead><tr>
          <th className="whitespace-nowrap border-b px-3 py-2 text-xs font-semibold text-slate-500">Période</th>
          <th className="whitespace-nowrap border-b px-3 py-2 text-xs font-semibold text-slate-500">Statut</th>
          {ZONE_TARGETS.map(([key, label, money]) => <th key={key} className="whitespace-nowrap border-b px-3 py-2 text-right text-xs font-semibold text-slate-500">{label}{money ? ' (F)' : ''}</th>)}
        </tr></thead>
        <tbody>{versions.map(g => { const [lib, cls] = statut(g); return <tr key={g.id} className="border-b border-slate-100">
          <td className="whitespace-nowrap px-3 py-2 text-xs">{frDate(g.date_debut)} → {frDate(g.date_fin)}{g.titre && <span className="block text-slate-400">{g.titre}</span>}</td>
          <td className="px-3 py-2"><span className={'rounded-full px-2 py-0.5 text-xs font-semibold ' + cls}>{lib}</span></td>
          {ZONE_TARGETS.map(([key]) => <td key={key} className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{formatNumber(Number(g[key] ?? 0))}</td>)}
        </tr> })}</tbody>
      </table>
    </div>

    <h3 className="mt-6 text-sm font-bold">Journal des modifications</h3>
    {journal === null && <p className="mt-2 text-sm text-slate-500">Chargement…</p>}
    {journalError && <p className="mt-2 text-sm text-amber-700">{journalError}</p>}
    {journal && !journalError && journal.length === 0 && <p className="mt-2 text-sm text-slate-500">Aucune modification enregistrée depuis la mise en place du journal.</p>}
    {journal && journal.length > 0 && <ol className="mt-2 space-y-2">
      {journal.map(j => { const diffs = changements(j); const g = (j.apres || j.avant) as Record<string, unknown> | null; return <li key={j.id} className="rounded-xl border border-slate-200 p-3 text-sm">
        <div className="flex flex-wrap items-baseline justify-between gap-2">
          <p><strong>{libelleAction(j)}</strong>{g && <span className="ml-2 text-xs text-slate-500">objectif du {frDate(String(g.date_debut))} au {frDate(String(g.date_fin))}</span>}</p>
          <p className="text-xs text-slate-500">{new Date(j.created_at).toLocaleString('fr-FR', { timeZone: 'Africa/Lome', dateStyle: 'medium', timeStyle: 'short' })}{j.auteur && ` · ${auteurs[j.auteur] || 'Utilisateur'}`}</p>
        </div>
        {diffs.length > 0 && <ul className="mt-1 list-disc pl-5 text-xs text-slate-600">{diffs.map(d => <li key={d}>{d}</li>)}</ul>}
      </li> })}
    </ol>}
  </dialog>
}

type ZoneTargetKey = typeof ZONE_TARGETS[number][0]
function BulkGoalEditor({ zones, reference, current, close, done }: { zones: Zone[]; reference: string; current: (zoneId: string) => ZoneGoal | undefined; close: () => void; done: () => void }) {
  const avecObjectif = zones.some(z => current(z.id))
  const [mode, setMode] = useState<'identique' | 'grille'>('grille')
  const [debut, setDebut] = useState(avecObjectif ? premierDuMoisSuivant(reference) : reference.slice(0, 7) + '-01')
  const [fin, setFin] = useState('')
  const [titre, setTitre] = useState('')
  const [communes, setCommunes] = useState<Record<string, string>>(() => Object.fromEntries(ZONE_TARGETS.map(([k]) => [k, '0'])))
  const [grille, setGrille] = useState<Record<string, Record<string, string>>>(() => Object.fromEntries(zones.map(z => [z.id, Object.fromEntries(ZONE_TARGETS.map(([k]) => [k, String(current(z.id)?.[k] ?? 0)]))])))
  const [outilChamp, setOutilChamp] = useState<ZoneTargetKey | 'tous'>('tous')
  const [outilValeur, setOutilValeur] = useState('')
  const [outilPct, setOutilPct] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const dialog = useRef<HTMLDialogElement>(null)
  const lock = useRef(false)
  useEffect(() => { dialog.current?.showModal() }, [])

  const champs = (outilChamp === 'tous' ? ZONE_TARGETS.map(t => t[0]) : [outilChamp]) as string[]
  function appliquerValeur() {
    const v = Number(outilValeur)
    if (outilValeur === '' || !Number.isFinite(v) || v < 0) { setError('Valeur à appliquer invalide.'); return }
    setError('')
    setGrille(prev => Object.fromEntries(Object.entries(prev).map(([zid, row]) => [zid, { ...row, ...Object.fromEntries(champs.map(k => [k, String(v)])) }])))
  }
  function appliquerPct() {
    const p = Number(outilPct)
    if (outilPct === '' || !Number.isFinite(p) || p <= -100) { setError('Pourcentage invalide.'); return }
    setError('')
    // Arrondi à l'unité : montants en FCFA, compteurs entiers.
    setGrille(prev => Object.fromEntries(Object.entries(prev).map(([zid, row]) => [zid, { ...row, ...Object.fromEntries(champs.map(k => [k, String(Math.round(Number(row[k] || 0) * (1 + p / 100)))])) }])))
  }

  async function save(e: FormEvent) {
    e.preventDefault(); if (lock.current) return
    if (!validDate(debut) || (fin && (!validDate(fin) || debut > fin))) { setError('Date d’effet ou date de fin invalide.'); return }
    const valeurs = (zid: string) => mode === 'identique' ? communes : grille[zid]
    const invalide = zones.some(z => Object.values(valeurs(z.id)).some(v => !Number.isFinite(Number(v)) || Number(v) < 0))
      || zones.some(z => ZONE_TARGETS.some(([k, , money]) => !money && !Number.isInteger(Number(valeurs(z.id)[k] || 0))))
    if (invalide) { setError('Cibles invalides (nombres positifs, entiers pour les compteurs).'); return }
    lock.current = true; setBusy(true); setError('')
    try {
      const lignes = zones.map(z => ({ zone_id: z.id, cibles: Object.fromEntries(ZONE_TARGETS.map(([k]) => [k, Number(valeurs(z.id)[k] || 0)])) }))
      const r = await supabase.rpc('objectifs_zones_nouvelle_version_masse', { p_date_effet: debut, p_lignes: lignes, p_titre: titre.trim() || null, p_date_fin: fin || null })
      assertRpc(r.data, r.error); done()
    } catch (e) { setError((e as Error).message) } finally { lock.current = false; setBusy(false) }
  }

  return <dialog ref={dialog} aria-labelledby="bulk-goal-title" onCancel={e => { e.preventDefault(); if (!busy) close() }} className="m-auto max-h-[92vh] w-[calc(100%-2rem)] max-w-6xl overflow-auto rounded-2xl bg-white p-6 text-slate-900 backdrop:bg-slate-950/60">
    <form onSubmit={save}>
      <div className="mb-5 flex items-center justify-between gap-3">
        <h2 id="bulk-goal-title" className="text-xl font-bold">Nouvel objectif · {zones.length} zone(s)</h2>
        <button type="button" disabled={busy} className={button} onClick={close}>Fermer</button>
      </div>
      <fieldset disabled={busy} className="space-y-4">
        <p className="rounded-xl bg-blue-50 p-3 text-xs text-blue-900">Même date d’effet pour toutes les zones cochées. Pour chaque zone, l’objectif en vigueur est clôturé la veille et conservé dans l’historique. L’enregistrement est groupé : si une zone est refusée, aucune n’est modifiée.</p>
        <div className="grid gap-4 sm:grid-cols-3">
          <label className="text-sm">Date d’effet<input required type="date" className={input} value={debut} onChange={e => setDebut(e.target.value)} /></label>
          <label className="text-sm">Fin (facultatif)<input type="date" className={input} value={fin} onChange={e => setFin(e.target.value)} />
            <span className="mt-1 block text-xs text-slate-500">Vide : jusqu’à la fin de l’objectif remplacé, sinon jusqu’au 31 décembre.</span>
          </label>
          <label className="text-sm">Titre (facultatif)<input className={input} value={titre} onChange={e => setTitre(e.target.value)} /></label>
        </div>
        <div role="group" aria-label="Mode de saisie" className="inline-flex rounded-xl border border-slate-200 p-1">
          {([['grille', 'Valeurs par zone'], ['identique', 'Mêmes valeurs pour toutes']] as const).map(([id, label]) =>
            <button key={id} type="button" aria-pressed={mode === id} onClick={() => setMode(id)}
              className={'rounded-lg px-3 py-2 text-sm font-semibold ' + (mode === id ? 'bg-blue-700 text-white' : 'text-slate-600 hover:bg-slate-100')}>{label}</button>)}
        </div>
        <p className="text-xs text-slate-500">Cibles <strong>mensuelles</strong> (FCFA pour les montants). Une cible à zéro n’est pas suivie.</p>

        {mode === 'identique' ? <>
          <p className="text-xs text-slate-500">Zones : {zones.map(z => `${z.nom} #${z.numero}`).join(', ')}</p>
          <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
            {ZONE_TARGETS.map(([key, label, money]) => <label key={key} className="text-xs">{label}{money ? ' (F)' : ''}
              <input type="number" min="0" step={money ? '0.01' : '1'} className={input} value={communes[key]} onChange={e => setCommunes({ ...communes, [key]: e.target.value })} />
            </label>)}
          </div>
        </> : <>
          <div className="flex flex-wrap items-end gap-3 rounded-xl border border-slate-200 p-3">
            <label className="text-sm font-medium text-slate-600">Indicateur
              <select className={input + ' mt-1'} value={outilChamp} onChange={e => setOutilChamp(e.target.value as typeof outilChamp)}>
                <option value="tous">Tous les indicateurs</option>
                {ZONE_TARGETS.map(([k, label]) => <option key={k} value={k}>{label}</option>)}
              </select>
            </label>
            <label className="text-sm font-medium text-slate-600">Même valeur pour toutes
              <span className="mt-1 flex gap-2"><input type="number" min="0" className={input + ' w-32'} value={outilValeur} onChange={e => setOutilValeur(e.target.value)} /><button type="button" className={button} onClick={appliquerValeur}>Appliquer</button></span>
            </label>
            <label className="text-sm font-medium text-slate-600">Ajuster de (%)
              <span className="mt-1 flex gap-2"><input type="number" step="0.1" placeholder="ex. 10 ou -5" className={input + ' w-32'} value={outilPct} onChange={e => setOutilPct(e.target.value)} /><button type="button" className={button} onClick={appliquerPct}>Appliquer</button></span>
            </label>
          </div>
          <div className="overflow-x-auto">
            <table className="w-full text-left text-sm">
              <thead><tr>
                <th className="whitespace-nowrap border-b px-2 py-2 text-xs font-semibold text-slate-500">Zone</th>
                {ZONE_TARGETS.map(([key, label, money]) => <th key={key} className="whitespace-nowrap border-b px-2 py-2 text-right text-xs font-semibold text-slate-500">{label}{money ? ' (F)' : ''}</th>)}
              </tr></thead>
              <tbody>{zones.map(z => <tr key={z.id} className="border-b border-slate-100">
                <td className="whitespace-nowrap px-2 py-1.5"><strong>{z.nom}</strong><span className="ml-1 text-xs text-slate-400">#{z.numero}</span>{!current(z.id) && <span className="ml-2 text-xs text-amber-700">sans objectif</span>}</td>
                {ZONE_TARGETS.map(([key, label, money]) => <td key={key} className="px-1 py-1.5">
                  <input type="number" min="0" step={money ? '0.01' : '1'} aria-label={`${label} · ${z.nom}`} className="w-28 rounded-lg border border-slate-200 px-2 py-1.5 text-right text-sm tabular-nums" value={grille[z.id][key]} onChange={e => setGrille({ ...grille, [z.id]: { ...grille[z.id], [key]: e.target.value } })} />
                </td>)}
              </tr>)}</tbody>
              <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
                <td className="px-2 py-2 text-xs">Total sélection</td>
                {ZONE_TARGETS.map(([key]) => <td key={key} className="whitespace-nowrap px-2 py-2 text-right text-xs tabular-nums">{formatNumber(zones.reduce((s, z) => s + Number(grille[z.id][key] || 0), 0))}</td>)}
              </tr></tfoot>
            </table>
          </div>
          <p className="text-xs text-slate-500">Valeurs pré-remplies avec l’objectif en vigueur au {frDate(reference)}.</p>
        </>}
        {error && <p role="alert" className="text-red-700">{error}</p>}
        <button className={button + ' !bg-blue-700 !text-white'}>{busy ? 'Enregistrement…' : `Appliquer à ${zones.length} zone(s)`}</button>
      </fieldset>
    </form>
  </dialog>
}
