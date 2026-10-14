'use client'
import { useState } from 'react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatNumber, todayLome } from '@/lib/agent-reporting'
import { NetworkState } from './NetworkWorkspace'
import AgentExportButtons from './AgentExportButtons'
import { networkPanel as panel, networkInput as input, type Directory } from './network-ui'

const INDICATORS = [
  ['cible_montant_smart', 'Collecte', true],
  ['cible_commissions', 'Commission', true],
  ['cible_adhesions', 'Adhésion Tontine', false],
  ['cible_reactivations_nb', 'Réactivation', false],
  ['cible_comptes_dat', 'Ouverture de compte', false],
  ['cible_depot_pe', 'Plan Épargne', true],
  ['cible_assurances_nb', 'Assurances', false],
] as const

type Ligne = { agent_id: string; prenom: string; nom: string; agence_nom: string | null; zones: string[]; objectif: number; realise: number; taux: number | null; ecart: number; autres_ecarts: number; nb_regularisations: number }
type Board = { ok: true; champ: string; mois: number; annee: number; lignes: Ligne[]; total: { objectif: number; realise: number; ecart: number; taux: number | null } }

export default function ZoneDashboard({ directory }: { directory: Directory }) {
  const [champ, setChamp] = useState<typeof INDICATORS[number][0]>('cible_montant_smart')
  const [month, setMonth] = useState(todayLome().slice(0, 7))
  const [agence, setAgence] = useState('')
  const [equipe, setEquipe] = useState('')
  const [agent, setAgent] = useState('')

  const mois = Number(month.slice(5, 7)), annee = Number(month.slice(0, 4))
  const valid = annee > 0 && mois >= 1 && mois <= 12
  const money = INDICATORS.find(i => i[0] === champ)![2]
  const rpc = useTeamRpc<Board>('objectifs_tableau_bord_zone', {
    p_champ: champ, p_mois: mois, p_annee: annee,
    p_agence_id: agence || null, p_equipe_id: equipe || null, p_agent_id: agent || null,
    p_statuts: ['validee'],
  }, valid)

  const fmt = (v: number | null) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + (money ? ' F' : '')
  const taux = (v: number | null) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + ' %'
  const teams = directory.teams.filter(t => !agence || t.agence_id === agence)
  const members = directory.members.filter(m => (!agence || m.agence_id === agence) && (!equipe || m.equipe_id === equipe) && ['agent', 'chef'].includes(m.role))

  return <div className="space-y-5">
    <section className={panel}>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-xl font-bold">Tableau de bord des objectifs</h2>
          <p className="mt-2 text-sm text-slate-500">Objectif (dérivé des zones) vs réalisé des fiches validées, pour l’indicateur et le mois choisis. Taux = Réalisé / Objectif.</p>
        </div>
        <AgentExportButtons disabled={!rpc.data || rpc.busy || !valid} target={{ type: 'tableau_bord_zone', champ, mois, annee, agenceId: agence || null, equipeId: equipe || null, membreId: agent || null }} />
      </div>
      <div className="mt-5 grid gap-3 sm:grid-cols-2 xl:grid-cols-5">
        <label className="text-xs text-slate-500">Indicateur
          <select aria-label="Indicateur" className={input + ' mt-1'} value={champ} onChange={e => setChamp(e.target.value as typeof champ)}>
            {INDICATORS.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
          </select>
        </label>
        <label className="text-xs text-slate-500">Mois
          <input aria-label="Mois" type="month" className={input + ' mt-1'} value={month} onChange={e => setMonth(e.target.value)} />
        </label>
        <label className="text-xs text-slate-500">Agence
          <select aria-label="Agence" className={input + ' mt-1'} value={agence} onChange={e => { setAgence(e.target.value); setEquipe(''); setAgent('') }}>
            <option value="">Toutes</option>{directory.agencies.map(a => <option key={a.id} value={a.id}>{a.nom}</option>)}
          </select>
        </label>
        <label className="text-xs text-slate-500">Équipe
          <select aria-label="Équipe" className={input + ' mt-1'} value={equipe} onChange={e => { setEquipe(e.target.value); setAgent('') }}>
            <option value="">Toutes</option>{teams.map(t => <option key={t.id} value={t.id}>{t.nom}</option>)}
          </select>
        </label>
        <label className="text-xs text-slate-500">Collaborateur
          <select aria-label="Collaborateur" className={input + ' mt-1'} value={agent} onChange={e => setAgent(e.target.value)}>
            <option value="">Tous</option>{members.map(m => <option key={m.id} value={m.id}>{m.prenom} {m.nom}{m.role === 'chef' ? ' · Chef' : ''}</option>)}
          </select>
        </label>
      </div>
    </section>

    {!valid && <p role="alert" className="text-red-700">Mois invalide.</p>}
    <NetworkState {...rpc} />

    {rpc.data && <>
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        <article className={panel}><p className="text-xs text-slate-500">Objectif total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(rpc.data.total.objectif)}</p></article>
        <article className={panel}><p className="text-xs text-slate-500">Réalisé total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(rpc.data.total.realise)}</p></article>
        <article className={panel}><p className="text-xs text-slate-500">Taux global</p><p className={'mt-2 text-2xl font-bold tabular-nums ' + ((rpc.data.total.taux ?? 0) >= 100 ? 'text-emerald-700' : 'text-blue-700')}>{taux(rpc.data.total.taux)}</p></article>
        <article className={panel}><p className="text-xs text-slate-500">Écart total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(rpc.data.total.ecart)}</p></article>
      </div>

      <section className={panel + ' min-w-0'}>
        <div className="overflow-x-auto">
          <table className="w-full text-left text-sm">
            <thead><tr>
              {['Zone', 'Agence', 'Collaborateur'].map(h => <th key={h} className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">{h}</th>)}
              {['Objectif', 'Réalisé', 'Taux', 'Écart', 'Autres écarts', 'Régul.'].map(h => <th key={h} className="whitespace-nowrap border-b px-3 py-3 text-right text-xs font-semibold text-slate-500">{h}</th>)}
            </tr></thead>
            <tbody>
              {rpc.data.lignes.map(l => <tr key={l.agent_id} className="border-b border-slate-100 hover:bg-slate-50">
                <td className="px-3 py-3 text-xs text-slate-500">{l.zones?.length ? l.zones.join(', ') : <span className="text-amber-700">—</span>}</td>
                <td className="px-3 py-3 text-xs">{l.agence_nom || '—'}</td>
                <td className="px-3 py-3"><strong>{l.prenom} {l.nom}</strong></td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.objectif)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.realise)}</td>
                <td className={'whitespace-nowrap px-3 py-3 text-right tabular-nums font-semibold ' + (l.taux === null ? 'text-slate-400' : l.taux >= 100 ? 'text-emerald-700' : 'text-blue-700')}>{taux(l.taux)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.ecart)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{formatNumber(Number(l.autres_ecarts))} F</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{l.nb_regularisations}</td>
              </tr>)}
              {rpc.data.lignes.length === 0 && <tr><td colSpan={9} className="px-3 py-6 text-sm text-slate-500">Aucun collaborateur pour cette sélection.</td></tr>}
            </tbody>
            {rpc.data.lignes.length > 0 && <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
              <td className="px-3 py-3">Total</td><td className="px-3 py-3" /><td className="px-3 py-3" />
              <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(rpc.data.total.objectif)}</td>
              <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(rpc.data.total.realise)}</td>
              <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{taux(rpc.data.total.taux)}</td>
              <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(rpc.data.total.ecart)}</td>
              <td className="px-3 py-3" /><td className="px-3 py-3" />
            </tr></tfoot>}
          </table>
        </div>
        <p className="mt-4 text-xs text-slate-500">Objectif = somme des objectifs des zones de l’agent (mensuel). Réalisé = fiches validées du mois. « Autres écarts » = manquant/surplus restants SMART.</p>
      </section>
    </>}
  </div>
}
