'use client'
import { useCallback, useEffect, useRef, useState } from 'react'
import { supabase } from '@/lib/supabase'
import { fetchAllRows } from '@/lib/supabase-pagination'
import { assertRpc } from '@/lib/agent-reporting'
import { networkPanel as panel, networkInput as input, networkButton as button, type Directory } from './network-ui'
import { AffectationsTable } from './ZoneAssignmentHistory'
import FichesSansZone, { CoherenceFiches } from './FichesSansZone'

// Affectation agents ↔ zones. Admin uniquement (RPC admin_gerer_zones_agent).
// Prérequis des objectifs dérivés : l'objectif d'un agent = somme de ses zones.
type Zone = { id: string; nom: string; numero: number; actif: boolean }
// Zone actuellement affectée mais hors de la liste (zone inactive, ou zone d'une AUTRE agence).
type ZoneHors = Zone & { agence_id: string | null }
type Member = Directory['members'][number]

export default function ZoneAssignments({ directory }: { directory: Directory }) {
  const [agency, setAgency] = useState('')
  const [zones, setZones] = useState<Zone[]>([])
  const [links, setLinks] = useState<Record<string, string[]>>({})
  const [hors, setHors] = useState<Record<string, ZoneHors>>({})
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [edit, setEdit] = useState<Member | null>(null)
  const [revision, setRevision] = useState(0)
  const sequence = useRef(0)

  const agents = directory.members.filter(m => m.agence_id === agency && ['agent', 'chef'].includes(m.role))

  const load = useCallback(async () => {
    if (!agency) { setZones([]); setLinks({}); return }
    const id = ++sequence.current
    setBusy(true); setError('')
    try {
      const agentIds = directory.members.filter(m => m.agence_id === agency && ['agent', 'chef'].includes(m.role)).map(m => m.id)
      const z = await fetchAllRows<Zone>((from, to) => supabase.from('zones').select('id,nom,numero,actif').eq('agence_id', agency).eq('actif', true).order('numero').range(from, to))
      if (z.error) throw new Error('Zones indisponibles.')
      const l = agentIds.length ? await fetchAllRows<{ agent_id: string; zone_id: string }>((from, to) => supabase.from('agent_zones').select('agent_id,zone_id').in('agent_id', agentIds).range(from, to)) : { data: [], error: null }
      if (l.error) throw new Error('Affectations indisponibles.')
      if (id !== sequence.current) return
      const map: Record<string, string[]> = {}
      for (const row of l.data || []) (map[row.agent_id] ||= []).push(row.zone_id)
      const connues = new Set((z.data || []).map(x => x.id))
      const inconnues = [...new Set(Object.values(map).flat())].filter(zid => !connues.has(zid))
      const h = inconnues.length ? await supabase.from('zones').select('id,nom,numero,actif,agence_id').in('id', inconnues) : { data: [], error: null }
      if (h.error) throw new Error('Zones indisponibles.')
      if (id !== sequence.current) return
      setZones(z.data || []); setLinks(map); setHors(Object.fromEntries((h.data as ZoneHors[] || []).map(x => [x.id, x])))
    } catch (e) { if (id === sequence.current) setError((e as Error).message) }
    finally { if (id === sequence.current) setBusy(false) }
  }, [agency, directory.members])
  const cancel = useCallback(() => { sequence.current++ }, [])
  useEffect(() => { const t = setTimeout(() => void load(), 0); return () => { clearTimeout(t); cancel() } }, [load, cancel])

  const zoneName = (zid: string) => {
    const z = zones.find(x => x.id === zid); if (z) return `${z.nom} #${z.numero}`
    const o = hors[zid]; if (!o) return 'Zone'
    return `${o.nom} #${o.numero} · ${o.agence_id !== agency ? `autre agence (${directory.agencies.find(a => a.id === o.agence_id)?.nom ?? '?'})` : 'inactive'}`
  }
  const horsAgence = (zid: string) => !!hors[zid] && hors[zid].agence_id !== agency
  const agentsSansZone = agents.filter(a => !(links[a.id]?.length))
  const zonesSansAgent = zones.filter(z => !agents.some(a => links[a.id]?.includes(z.id)))

  return <div className="space-y-5">
    <section className={panel}>
      <h2 className="text-xl font-bold">Affectation des agents aux zones</h2>
      <p className="mt-2 text-sm text-slate-500">Réservé à l’administration. L’objectif d’un agent est la somme des objectifs des zones qui lui sont affectées — une affectation correcte conditionne la justesse des objectifs dérivés.</p>
      <label className="mt-5 block max-w-sm text-xs text-slate-500">Agence
        <select aria-label="Agence" className={input + ' mt-1'} value={agency} onChange={e => setAgency(e.target.value)}>
          <option value="">Choisir une agence…</option>
          {directory.agencies.map(a => <option key={a.id} value={a.id}>{a.nom}{a.actif ? '' : ' · inactive'}</option>)}
        </select>
      </label>
    </section>

    <CoherenceFiches revision={revision} onAgence={setAgency} />
    <FichesSansZone directory={directory} revision={revision} onAgence={setAgency} />

    {busy && <p role="status" className="py-6 text-sm text-slate-500">Chargement…</p>}
    {error && <div role="alert" className="rounded-xl bg-red-50 p-4 text-sm text-red-800"><p>{error}</p><button className={button + ' mt-3'} onClick={() => void load()}>Réessayer</button></div>}

    {agency && !busy && !error && <>
      <div className="grid gap-3 sm:grid-cols-3">
        <article className={panel}><p className="text-xs text-slate-500">Agents / chefs</p><p className="mt-2 text-2xl font-bold">{agents.length}</p></article>
        <article className={panel}><p className="text-xs text-slate-500">Agents sans zone</p><p className={'mt-2 text-2xl font-bold ' + (agentsSansZone.length ? 'text-amber-700' : 'text-emerald-700')}>{agentsSansZone.length}</p></article>
        <article className={panel}><p className="text-xs text-slate-500">Zones sans agent</p><p className={'mt-2 text-2xl font-bold ' + (zonesSansAgent.length ? 'text-amber-700' : 'text-emerald-700')}>{zonesSansAgent.length}</p></article>
      </div>

      <section className={panel + ' min-w-0'}>
        <div className="overflow-x-auto">
          <table className="w-full text-left text-sm">
            <thead><tr>
              <th className="border-b px-3 py-3 text-xs font-semibold text-slate-500">Collaborateur</th>
              <th className="border-b px-3 py-3 text-xs font-semibold text-slate-500">Rôle</th>
              <th className="border-b px-3 py-3 text-xs font-semibold text-slate-500">Zones affectées</th>
              <th className="border-b px-3 py-3 text-xs font-semibold text-slate-500">Action</th>
            </tr></thead>
            <tbody>
              {agents.map(a => <tr key={a.id} className="border-b border-slate-100 hover:bg-slate-50">
                <td className="px-3 py-3"><strong>{a.prenom} {a.nom}</strong>{(!a.actif || a.statut !== 'actif') && <span className="ml-2 text-xs text-slate-400">· non actif</span>}</td>
                <td className="px-3 py-3 text-xs">{a.role === 'chef' ? 'Chef' : 'Agent'}</td>
                <td className="px-3 py-3">{links[a.id]?.length
                  ? <span className="flex flex-wrap gap-1">{links[a.id].map(zid => <span key={zid} title={horsAgence(zid) ? 'Zone d’une autre agence : le collaborateur ne peut pas saisir de fiche sur cette zone. Retirez-la (Affecter).' : undefined} className={'rounded-full px-2 py-0.5 text-xs ' + (horsAgence(zid) ? 'bg-red-50 font-semibold text-red-800' : 'bg-blue-50 text-blue-800')}>{zoneName(zid)}</span>)}</span>
                  : <span className="text-xs text-amber-700">Aucune zone</span>}</td>
                <td className="px-3 py-3"><button className="whitespace-nowrap font-semibold text-blue-700" onClick={() => setEdit(a)}>Affecter</button></td>
              </tr>)}
              {agents.length === 0 && <tr><td colSpan={4} className="px-3 py-6 text-sm text-slate-500">Aucun agent ou chef dans cette agence.</td></tr>}
            </tbody>
          </table>
        </div>
      </section>

      {zonesSansAgent.length > 0 && <section className={panel}>
        <h3 className="font-bold">Zones sans agent</h3>
        <p className="mt-2 flex flex-wrap gap-1">{zonesSansAgent.map(z => <span key={z.id} className="rounded-full bg-amber-50 px-2 py-0.5 text-xs text-amber-800">{z.nom} #{z.numero}</span>)}</p>
      </section>}

      <section className={panel + ' min-w-0'}>
        <h3 className="font-bold">Historique des affectations</h3>
        <p className="mb-4 mt-1 text-sm text-slate-500">Qui a été affecté à quelle zone, et sur quelle période. Chaque affectation ou retrait est daté automatiquement.</p>
        <AffectationsTable filtre={{ agenceId: agency }} vue="agence" revision={revision} />
      </section>
    </>}

    {edit && <AssignEditor agent={edit} zones={zones} autres={(links[edit.id] || []).filter(zid => !zones.some(z => z.id === zid)).map(zid => ({ id: zid, libelle: zoneName(zid), horsAgence: horsAgence(zid) }))} current={links[edit.id] || []} close={() => setEdit(null)} done={() => { setEdit(null); setRevision(r => r + 1); void load() }} />}
  </div>
}

function AssignEditor({ agent, zones, autres, current, close, done }: { agent: Member; zones: Zone[]; autres: { id: string; libelle: string; horsAgence: boolean }[]; current: string[]; close: () => void; done: () => void }) {
  const [selected, setSelected] = useState<string[]>(current)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const dialog = useRef<HTMLDialogElement>(null)
  const lock = useRef(false)
  useEffect(() => { dialog.current?.showModal() }, [])

  async function save() {
    if (lock.current) return
    lock.current = true; setBusy(true); setError('')
    try {
      const r = await supabase.rpc('admin_gerer_zones_agent', { p_agent_id: agent.id, p_zone_ids: selected })
      assertRpc(r.data, r.error); done()
    } catch (e) { setError((e as Error).message) } finally { lock.current = false; setBusy(false) }
  }

  return <dialog ref={dialog} aria-labelledby="assign-title" onCancel={e => { e.preventDefault(); if (!busy) close() }} className="m-auto max-h-[90vh] w-[calc(100%-2rem)] max-w-lg overflow-auto rounded-2xl bg-white p-6 text-slate-900 backdrop:bg-slate-950/60">
    <div className="mb-4 flex items-center justify-between">
      <h2 id="assign-title" className="text-xl font-bold">Zones · {agent.prenom} {agent.nom}</h2>
      <button type="button" disabled={busy} className={button} onClick={close}>Fermer</button>
    </div>
    <fieldset disabled={busy} className="space-y-3">
      {zones.length === 0 ? <p className="text-sm text-slate-500">Aucune zone active dans cette agence.</p> : zones.map(z => <label key={z.id} className="flex items-center gap-2 text-sm">
        <input type="checkbox" checked={selected.includes(z.id)} onChange={e => setSelected(e.target.checked ? [...selected, z.id] : selected.filter(id => id !== z.id))} />
        {z.nom} <span className="text-xs text-slate-400">#{z.numero}</span>
      </label>)}
      {autres.length > 0 && <div className="rounded-xl bg-red-50 p-3">
        <p className="text-xs font-semibold text-red-800">Autres zones actuellement affectées</p>
        {autres.map(z => <label key={z.id} className="mt-2 flex items-start gap-2 text-sm text-red-900">
          <input type="checkbox" className="mt-1" checked={selected.includes(z.id)} onChange={e => setSelected(e.target.checked ? [...selected, z.id] : selected.filter(id => id !== z.id))} />
          <span>{z.libelle}{z.horsAgence && <span className="block text-xs">Le collaborateur ne peut pas saisir de fiche sur cette zone (elle n’appartient pas à son agence). Décochez-la pour la retirer.</span>}</span>
        </label>)}
      </div>}
      <p className="text-xs text-slate-500">{selected.length} zone(s) sélectionnée(s). L’enregistrement remplace l’affectation actuelle de ce collaborateur.</p>
      {error && <p role="alert" className="text-red-700">{error}</p>}
      <button className={button + ' !bg-blue-700 !text-white'} onClick={() => void save()}>{busy ? 'Enregistrement…' : 'Enregistrer les zones'}</button>
    </fieldset>
  </dialog>
}
