'use client'
import { useState } from 'react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatNumber, todayLome } from '@/lib/agent-reporting'
import { ContributionsDetail, ZONE_INDICATORS, type Contribution } from './ZoneDashboard'

// Objectifs O1 : pas d'objectif individuel. Le collaborateur voit son réalisé par période
// et sa contribution aux zones où il a travaillé, comparée à l'objectif de chaque zone en vigueur.
type Ligne = { agent_id: string; realise: number; contributions?: Contribution[] }
type Board = { ok: true; lignes: Ligne[] }

export default function AgentZoneObjectives({ agentId, isDark = false }: { agentId: string; isDark?: boolean }) {
  const [champ, setChamp] = useState<typeof ZONE_INDICATORS[number][0]>('cible_montant_smart')
  const [periodicite, setPeriodicite] = useState<'journalier' | 'mensuel' | 'annuel'>('mensuel')
  const [jour, setJour] = useState(todayLome())
  const [month, setMonth] = useState(todayLome().slice(0, 7))
  const [year, setYear] = useState(todayLome().slice(0, 4))
  const dateReference = periodicite === 'journalier' ? jour : periodicite === 'annuel' ? `${year}-01-01` : `${month}-01`
  const valid = /^\d{4}-\d{2}-\d{2}$/.test(dateReference) && Number.isFinite(Date.parse(dateReference))
  const rpc = useTeamRpc<Board>('objectifs_tableau_bord_zone', {
    p_champ: champ, p_periodicite: periodicite, p_date_reference: dateReference,
    p_agence_id: null, p_equipe_id: null, p_agent_id: agentId, p_inclure_bloques: true, p_statuts: ['validee'],
  }, valid)

  const money = ZONE_INDICATORS.find(i => i[0] === champ)![2]
  const fmt = (v: number | null | undefined) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + (money ? ' F' : '')
  const moi = rpc.data?.lignes.find(l => l.agent_id === agentId) ?? rpc.data?.lignes[0]
  const contributions = moi?.contributions

  const card = isDark ? '#1e293b' : '#ffffff'
  const text = isDark ? '#f1f5f9' : '#1a1a2e'
  const sub = isDark ? '#94a3b8' : '#64748b'
  const border = isDark ? '#334155' : '#e2e8f0'
  const head = isDark ? '#0f172a' : '#f8fafc'
  const field = 'mt-1 block rounded-xl border px-3 py-2 text-sm'
  const fieldStyle = { backgroundColor: card, borderColor: border, color: text }

  return <section className="rounded-2xl border p-5" style={{ backgroundColor: card, borderColor: border, color: text }}>
    <div>
      <h2 className="text-lg font-bold">Mes contributions aux zones</h2>
      <p className="mt-1 text-sm" style={{ color: sub }}>Votre réalisé (fiches validées) et votre part dans chaque zone où vous avez travaillé, comparés à l’objectif de la zone en vigueur sur la période.</p>
    </div>
    <div className="mt-4 flex flex-wrap gap-3">
      <label className="text-sm font-medium" style={{ color: sub }}>Indicateur
        <select aria-label="Indicateur" value={champ} onChange={e => setChamp(e.target.value as typeof champ)} className={field} style={fieldStyle}>
          {ZONE_INDICATORS.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
        </select>
      </label>
      <label className="text-sm font-medium" style={{ color: sub }}>Période
        <select aria-label="Période" value={periodicite} onChange={e => setPeriodicite(e.target.value as typeof periodicite)} className={field} style={fieldStyle}>
          <option value="journalier">Jour</option><option value="mensuel">Mois</option><option value="annuel">Année</option>
        </select>
      </label>
      {periodicite === 'journalier'
        ? <label className="text-sm font-medium" style={{ color: sub }}>Jour<input aria-label="Jour" type="date" value={jour} onChange={e => setJour(e.target.value)} className={field} style={fieldStyle} /></label>
        : periodicite === 'annuel'
          ? <label className="text-sm font-medium" style={{ color: sub }}>Année<input aria-label="Année" type="number" min="2000" max="2100" value={year} onChange={e => setYear(e.target.value)} className={field} style={fieldStyle} /></label>
          : <label className="text-sm font-medium" style={{ color: sub }}>Mois<input aria-label="Mois" type="month" value={month} onChange={e => setMonth(e.target.value)} className={field} style={fieldStyle} /></label>}
    </div>

    {!valid && <p role="alert" className="mt-4 text-sm text-red-600">Période invalide.</p>}
    {rpc.busy && <p className="mt-4 text-sm" style={{ color: sub }}>Chargement…</p>}
    {rpc.error && <div role="alert" className="mt-4 rounded-xl bg-red-50 p-3 text-sm text-red-800">{rpc.error}<button className="ml-2 underline" onClick={() => void rpc.refresh()}>Réessayer</button></div>}

    {rpc.data && <>
      <div className="mt-4 rounded-xl p-4" style={{ backgroundColor: head }}>
        <p className="text-xs" style={{ color: sub }}>Mon réalisé sur la période</p>
        <p className="mt-1 text-2xl font-bold tabular-nums">{fmt(moi?.realise ?? 0)}</p>
      </div>
      {contributions === undefined
        ? <p className="mt-4 text-sm" style={{ color: sub }}>Le détail par zone sera disponible après la prochaine mise à jour.</p>
        : contributions.length === 0
          ? <p className="mt-4 rounded-xl p-3 text-sm" style={{ backgroundColor: head, color: sub }}>Aucune fiche validée dans une zone sur cette période.</p>
          : <div className="mt-4 overflow-x-auto"><ContributionsDetail contributions={contributions} fmt={fmt} dark={isDark} /></div>}
      <p className="mt-3 text-xs" style={{ color: sub }}>Part = votre réalisé ÷ réalisé total de la zone. Objectif de zone : mensuel ; jour = mensuel ÷ 20 ; année = somme des 12 mois.</p>
    </>}
  </section>
}
