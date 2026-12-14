'use client'
import { useEffect, useRef, useState } from 'react'
import { supabase } from '@/lib/supabase'
import { formatDate } from '@/lib/agent-reporting'
import { networkButton as button } from './network-ui'
import { EtatBadge } from './ZoneDashboard'

// Retours RI (lot R1) : historique des affectations collaborateur ↔ zone (qui, quelle zone, du … au …).
export type Affectation = {
  id: number; agent_id: string; collaborateur: string; role: string; agent_actif: boolean
  zone_id: string; zone_nom: string; zone_numero: number | null; zone_actif: boolean
  agence_id: string | null; agence_nom: string | null; agence_actif: boolean | null
  date_debut: string; date_fin: string | null; en_cours: boolean; origine: 'suivi' | 'reconstitue'; nb_fiches: number
}

type Filtre = { agenceId?: string | null; zoneId?: string | null; agentId?: string | null }

function useAffectations({ agenceId = null, zoneId = null, agentId = null }: Filtre, revision = 0) {
  const [state, setState] = useState<{ lignes: Affectation[] | null; error: string }>({ lignes: null, error: '' })
  useEffect(() => {
    let alive = true
    void (async () => {
      const r = await supabase.rpc('historique_affectations_zones', { p_agence_id: agenceId, p_zone_id: zoneId, p_agent_id: agentId })
      if (!alive) return
      const data = r.data as { ok: boolean; lignes?: Affectation[]; erreur?: string } | null
      if (r.error) setState({ lignes: [], error: /historique_affectations_zones|function/i.test(r.error.message) ? 'Historique des affectations indisponible : migration R1 à exécuter.' : 'Historique des affectations indisponible.' })
      else if (!data?.ok) setState({ lignes: [], error: data?.erreur || 'Historique des affectations indisponible.' })
      else setState({ lignes: data.lignes || [], error: '' })
    })()
    return () => { alive = false }
  }, [agenceId, zoneId, agentId, revision])
  return state
}

const duree = (a: Affectation) => {
  const fin = a.date_fin ? new Date(a.date_fin) : new Date()
  const jours = Math.max(1, Math.round((fin.getTime() - new Date(a.date_debut).getTime()) / 86400000) + 1)
  return jours < 60 ? `${jours} j` : `${Math.round(jours / 30.4)} mois`
}

export function AffectationsTable({ filtre, vue, revision = 0 }: { filtre: Filtre; vue: 'zone' | 'collaborateur' | 'agence'; revision?: number }) {
  const { lignes, error } = useAffectations(filtre, revision)
  const [encours, setEncours] = useState(false)
  if (lignes === null) return <p role="status" className="py-4 text-sm text-slate-500">Chargement de l’historique…</p>
  if (error) return <p role="alert" className="rounded-xl bg-amber-50 p-3 text-sm text-amber-800">{error}</p>
  const affichees = encours ? lignes.filter(l => l.en_cours) : lignes
  const reconstituees = lignes.some(l => l.origine === 'reconstitue')
  return <div>
    <label className="mb-3 flex items-center gap-2 text-sm text-slate-600"><input type="checkbox" checked={encours} onChange={e => setEncours(e.target.checked)} />Affectations en cours uniquement</label>
    <div className="overflow-x-auto">
      <table className="w-full text-left text-sm">
        <thead><tr>
          {[...(vue !== 'collaborateur' ? ['Collaborateur'] : []), ...(vue !== 'zone' ? ['Zone'] : []), 'Du', 'Au', 'Durée', 'Fiches', 'État'].map(h =>
            <th key={h} className={'whitespace-nowrap border-b px-3 py-2 text-xs font-semibold text-slate-500' + (h === 'Fiches' ? ' text-right' : '')}>{h}</th>)}
        </tr></thead>
        <tbody>
          {affichees.map(a => <tr key={a.id} className="border-b border-slate-100 hover:bg-slate-50">
            {vue !== 'collaborateur' && <td className="px-3 py-2"><strong>{a.collaborateur}</strong>{a.role === 'chef' && <span className="ml-1 text-xs text-slate-400">· Chef</span>}{!a.agent_actif && <span className="ml-2"><EtatBadge actif={false} /></span>}</td>}
            {vue !== 'zone' && <td className="px-3 py-2">{a.zone_nom} <span className="text-xs text-slate-400">#{a.zone_numero}</span>{!a.zone_actif && <span className="ml-2"><EtatBadge actif={false} /></span>}{vue === 'agence' ? null : a.agence_nom && <span className="block text-xs text-slate-400">{a.agence_nom}</span>}</td>}
            <td className="whitespace-nowrap px-3 py-2 tabular-nums">{formatDate(a.date_debut)}{a.origine === 'reconstitue' && <span title="Date reconstituée d’après les fiches (affectation antérieure au suivi)" className="ml-1 text-amber-600">*</span>}</td>
            <td className="whitespace-nowrap px-3 py-2 tabular-nums">{a.date_fin ? formatDate(a.date_fin) : <span className="font-semibold text-emerald-700">En cours</span>}</td>
            <td className="whitespace-nowrap px-3 py-2 text-xs text-slate-500">{duree(a)}</td>
            <td className="whitespace-nowrap px-3 py-2 text-right tabular-nums">{a.nb_fiches}</td>
            <td className="px-3 py-2">{a.en_cours ? <span className="inline-flex rounded-full bg-blue-50 px-2 py-0.5 text-xs font-semibold text-blue-800">Affecté</span> : <span className="inline-flex rounded-full bg-slate-100 px-2 py-0.5 text-xs font-semibold text-slate-600">Terminée</span>}</td>
          </tr>)}
          {affichees.length === 0 && <tr><td colSpan={7} className="px-3 py-5 text-sm text-slate-500">Aucune affectation enregistrée.</td></tr>}
        </tbody>
      </table>
    </div>
    {reconstituees && <p className="mt-3 text-xs text-slate-500"><span className="text-amber-600">*</span> Affectation antérieure au suivi : la date de début (et de fin pour les anciennes) est reconstituée d’après les fiches saisies dans la zone. Les changements faits à partir de maintenant sont datés exactement.</p>}
  </div>
}

export default function ZoneAssignmentHistoryDialog({ titre, filtre, vue, close }: { titre: string; filtre: Filtre; vue: 'zone' | 'collaborateur'; close: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null)
  useEffect(() => { dialog.current?.showModal() }, [])
  return <dialog ref={dialog} aria-labelledby="zone-assign-history-title" onCancel={e => { e.preventDefault(); close() }} className="m-auto max-h-[90vh] w-[calc(100%-2rem)] max-w-4xl overflow-auto rounded-2xl bg-white p-6 text-slate-900 backdrop:bg-slate-950/60">
    <div className="mb-5 flex items-center justify-between gap-3">
      <h2 id="zone-assign-history-title" className="text-xl font-bold">{titre}</h2>
      <button type="button" className={button} onClick={close}>Fermer</button>
    </div>
    <AffectationsTable filtre={filtre} vue={vue} />
  </dialog>
}
