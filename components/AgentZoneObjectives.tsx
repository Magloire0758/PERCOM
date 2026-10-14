'use client'
import { useState } from 'react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatNumber, todayLome } from '@/lib/agent-reporting'

type Indicateur = { champ: string; libelle: string; objectif: number; realise: number; taux: number | null; ecart: number }
type AgentTable = { ok: true; mois: number; annee: number; nb_zones: number; indicateurs: Indicateur[] }
const MONEY = new Set(['cible_montant_smart', 'cible_commissions', 'cible_depot_pe'])

export default function AgentZoneObjectives({ agentId, isDark = false }: { agentId: string; isDark?: boolean }) {
  const [month, setMonth] = useState(todayLome().slice(0, 7))
  const mois = Number(month.slice(5, 7)), annee = Number(month.slice(0, 4))
  const valid = annee > 0 && mois >= 1 && mois <= 12
  const rpc = useTeamRpc<AgentTable>('objectifs_agent_tableau', { p_agent_id: agentId, p_mois: mois, p_annee: annee }, valid)

  const card = isDark ? '#1e293b' : '#ffffff'
  const text = isDark ? '#f1f5f9' : '#1a1a2e'
  const sub = isDark ? '#94a3b8' : '#64748b'
  const border = isDark ? '#334155' : '#e2e8f0'
  const head = isDark ? '#0f172a' : '#f8fafc'

  const fmt = (v: number | null, champ: string) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + (MONEY.has(champ) ? ' F' : '')

  return <section className="rounded-2xl border p-5" style={{ backgroundColor: card, borderColor: border, color: text }}>
    <div className="flex flex-wrap items-center justify-between gap-3">
      <div>
        <h2 className="text-lg font-bold">Mes objectifs</h2>
        <p className="mt-1 text-sm" style={{ color: sub }}>Issus de vos zones · valeur mensuelle · réalisé des fiches validées du mois.</p>
      </div>
      <label className="text-xs" style={{ color: sub }}>Mois
        <input type="month" value={month} onChange={e => setMonth(e.target.value)} className="mt-1 block rounded-xl border px-3 py-2 text-sm" style={{ backgroundColor: card, borderColor: border, color: text }} />
      </label>
    </div>

    {!valid && <p role="alert" className="mt-4 text-sm text-red-600">Mois invalide.</p>}
    {rpc.busy && <p className="mt-4 text-sm" style={{ color: sub }}>Chargement…</p>}
    {rpc.error && <div role="alert" className="mt-4 rounded-xl bg-red-50 p-3 text-sm text-red-800">{rpc.error}<button className="ml-2 underline" onClick={() => void rpc.refresh()}>Réessayer</button></div>}

    {rpc.data && <>
      {rpc.data.nb_zones === 0 && <p className="mt-4 rounded-xl p-3 text-sm" style={{ backgroundColor: head, color: sub }}>Aucune zone ne vous est affectée pour l’instant : vos objectifs apparaîtront dès qu’une zone vous sera attribuée.</p>}
      <div className="mt-4 overflow-x-auto">
        <table className="w-full text-left text-sm">
          <thead><tr style={{ color: sub }}>
            <th className="border-b px-3 py-2 text-xs font-semibold" style={{ borderColor: border }}>Indicateur</th>
            {['Objectif', 'Réalisé', 'Taux', 'Écart'].map(h => <th key={h} className="border-b px-3 py-2 text-right text-xs font-semibold" style={{ borderColor: border }}>{h}</th>)}
          </tr></thead>
          <tbody>
            {rpc.data.indicateurs.map(ind => <tr key={ind.champ} style={{ borderColor: border }}>
              <td className="border-b px-3 py-2.5" style={{ borderColor: border }}>{ind.libelle}</td>
              <td className="border-b px-3 py-2.5 text-right tabular-nums" style={{ borderColor: border }}>{fmt(ind.objectif, ind.champ)}</td>
              <td className="border-b px-3 py-2.5 text-right tabular-nums" style={{ borderColor: border }}>{fmt(ind.realise, ind.champ)}</td>
              <td className="border-b px-3 py-2.5 text-right font-semibold tabular-nums" style={{ borderColor: border, color: ind.taux === null ? sub : ind.taux >= 100 ? '#059669' : '#2563eb' }}>{ind.taux === null ? '—' : formatNumber(ind.taux) + ' %'}</td>
              <td className="border-b px-3 py-2.5 text-right tabular-nums" style={{ borderColor: border }}>{fmt(ind.ecart, ind.champ)}</td>
            </tr>)}
          </tbody>
        </table>
      </div>
      <p className="mt-3 text-xs" style={{ color: sub }}>Objectif journalier = mensuel ÷ 20 · annuel = mensuel × 12.</p>
    </>}
  </section>
}
