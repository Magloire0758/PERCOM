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

// Vue collaborateur : agent_id/prenom/nom/zones. Vue zone : zone_id/zone_nom/zone_numero/collaborateurs/nb_fiches.
type Ligne = {
  agent_id?: string; prenom?: string; nom?: string; zones?: string[]
  zone_id?: string | null; zone_nom?: string; zone_numero?: number | null; collaborateurs?: string[]; nb_fiches?: number
  agence_nom: string | null; objectif: number; realise: number; taux: number | null; ecart: number; autres_ecarts: number; nb_regularisations: number
}
type Vue = 'collaborateur' | 'zone'
type Board = { ok: true; champ: string; periodicite: string; groupement?: Vue; lignes: Ligne[]; total: { objectif: number; realise: number; ecart: number; taux: number | null } }

// vueFixe : impose une vue (ex. chef = zones de son agence) et masque les filtres de périmètre,
// le serveur appliquant lui-même le périmètre du rôle.
export default function ZoneDashboard({ directory, vueFixe, titre, description }: { directory: Directory; vueFixe?: Vue; titre?: string; description?: string }) {
  const [champ, setChamp] = useState<typeof INDICATORS[number][0]>('cible_montant_smart')
  const [periodicite, setPeriodicite] = useState<'journalier' | 'mensuel' | 'annuel'>('mensuel')
  const [jour, setJour] = useState(todayLome())
  const [month, setMonth] = useState(todayLome().slice(0, 7))
  const [year, setYear] = useState(todayLome().slice(0, 4))
  const [excludeBlocked, setExcludeBlocked] = useState(false)
  const [agence, setAgence] = useState('')
  const [equipe, setEquipe] = useState('')
  const [agent, setAgent] = useState('')
  const [vueChoisie, setVue] = useState<Vue>('collaborateur')
  const vue = vueFixe ?? vueChoisie

  const dateReference = periodicite === 'journalier' ? jour : periodicite === 'annuel' ? `${year}-01-01` : `${month}-01`
  const valid = /^\d{4}-\d{2}-\d{2}$/.test(dateReference) && Number.isFinite(Date.parse(dateReference))
  const money = INDICATORS.find(i => i[0] === champ)![2]
  const rpc = useTeamRpc<Board>('objectifs_tableau_bord_zone', {
    p_champ: champ, p_periodicite: periodicite, p_date_reference: dateReference,
    p_agence_id: agence || null, p_equipe_id: equipe || null, p_agent_id: agent || null,
    p_inclure_bloques: !excludeBlocked, p_statuts: ['validee'],
    // Envoyé seulement en vue zone : la vue collaborateur reste compatible avec la RPC v2.
    ...(vue === 'zone' ? { p_groupement: 'zone' } : {}),
  }, valid)
  const parZone = rpc.data?.groupement === 'zone'

  const fmt = (v: number | null) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + (money ? ' F' : '')
  const taux = (v: number | null) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + ' %'
  const teams = directory.teams.filter(t => !agence || t.agence_id === agence)
  const members = directory.members.filter(m => (!agence || m.agence_id === agence) && (!equipe || m.equipe_id === equipe) && ['agent', 'chef'].includes(m.role))

  return <div className="space-y-5">
    <section className={panel}>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-xl font-bold">{titre || 'Tableau de bord des objectifs'}</h2>
          <p className="mt-2 text-sm text-slate-500">{description || 'Objectif (dérivé des zones) vs réalisé des fiches validées. Jour = mensuel ÷ 20 · Année = mensuel × 12. Taux = Réalisé / Objectif.'}</p>
        </div>
        <div className="flex flex-wrap items-center gap-3">
          {!vueFixe && <div role="group" aria-label="Vue du tableau" className="flex rounded-xl border border-slate-200 p-1">
            {([['collaborateur', 'Par collaborateur'], ['zone', 'Par zone']] as const).map(([id, label]) =>
              <button key={id} type="button" aria-pressed={vue === id} onClick={() => setVue(id)}
                className={'rounded-lg px-3 py-2 text-sm font-semibold ' + (vue === id ? 'bg-blue-700 text-white' : 'text-slate-600 hover:bg-slate-100')}>{label}</button>)}
          </div>}
          <AgentExportButtons disabled={!rpc.data || rpc.busy || !valid} target={{ type: 'tableau_bord_zone', champ, periodicite, dateReference, agenceId: agence || null, equipeId: equipe || null, membreId: agent || null, inclureBloques: !excludeBlocked, groupement: vue }} />
        </div>
      </div>
      <div className="mt-5 grid gap-3 sm:grid-cols-2 xl:grid-cols-6">
        <label className="text-xs text-slate-500">Indicateur
          <select aria-label="Indicateur" className={input + ' mt-1'} value={champ} onChange={e => setChamp(e.target.value as typeof champ)}>
            {INDICATORS.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
          </select>
        </label>
        <label className="text-xs text-slate-500">Période
          <select aria-label="Période" className={input + ' mt-1'} value={periodicite} onChange={e => setPeriodicite(e.target.value as typeof periodicite)}>
            <option value="journalier">Jour</option><option value="mensuel">Mois</option><option value="annuel">Année</option>
          </select>
        </label>
        {periodicite === 'journalier' ? <label className="text-xs text-slate-500">Jour
          <input aria-label="Jour" type="date" className={input + ' mt-1'} value={jour} onChange={e => setJour(e.target.value)} />
        </label> : periodicite === 'annuel' ? <label className="text-xs text-slate-500">Année
          <input aria-label="Année" type="number" min="2000" max="2100" className={input + ' mt-1'} value={year} onChange={e => setYear(e.target.value)} />
        </label> : <label className="text-xs text-slate-500">Mois
          <input aria-label="Mois" type="month" className={input + ' mt-1'} value={month} onChange={e => setMonth(e.target.value)} />
        </label>}
        {!vueFixe && <><label className="text-xs text-slate-500">Agence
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
        </label></>}
      </div>
      <label className="mt-4 flex items-center gap-2 text-xs text-slate-600"><input type="checkbox" checked={excludeBlocked} onChange={e => setExcludeBlocked(e.target.checked)} />Exclure les comptes bloqués des calculs</label>
    </section>

    {!valid && <p role="alert" className="text-red-700">Période invalide.</p>}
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
              {['Zone', 'Agence', parZone ? 'Collaborateurs affectés' : 'Collaborateur'].map(h => <th key={h} className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">{h}</th>)}
              {['Objectif', 'Réalisé', 'Taux', 'Écart', 'Autres écarts', 'Régul.'].map(h => <th key={h} className="whitespace-nowrap border-b px-3 py-3 text-right text-xs font-semibold text-slate-500">{h}</th>)}
            </tr></thead>
            <tbody>
              {rpc.data.lignes.map(l => <tr key={parZone ? (l.zone_id ?? 'sans-zone') : l.agent_id} className={'border-b border-slate-100 hover:bg-slate-50' + (parZone && !l.zone_id ? ' bg-slate-50 italic' : '')}>
                {parZone ? <>
                  <td className="px-3 py-3"><strong>{l.zone_id ? `${l.zone_nom} #${l.zone_numero}` : 'Sans zone'}</strong>{!!l.nb_fiches && <span className="ml-2 text-xs text-slate-400">{l.nb_fiches} fiche(s)</span>}</td>
                  <td className="px-3 py-3 text-xs">{l.agence_nom || '—'}</td>
                  <td className="px-3 py-3 text-xs text-slate-600">{l.collaborateurs?.length ? l.collaborateurs.join(', ') : <span className="text-amber-700">Aucun</span>}</td>
                </> : <>
                  <td className="px-3 py-3 text-xs text-slate-500">{l.zones?.length ? l.zones.join(', ') : <span className="text-amber-700">—</span>}</td>
                  <td className="px-3 py-3 text-xs">{l.agence_nom || '—'}</td>
                  <td className="px-3 py-3"><strong>{l.prenom} {l.nom}</strong></td>
                </>}
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.objectif)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.realise)}</td>
                <td className={'whitespace-nowrap px-3 py-3 text-right tabular-nums font-semibold ' + (l.taux === null ? 'text-slate-400' : l.taux >= 100 ? 'text-emerald-700' : 'text-blue-700')}>{taux(l.taux)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.ecart)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{formatNumber(Number(l.autres_ecarts))} F</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{l.nb_regularisations}</td>
              </tr>)}
              {rpc.data.lignes.length === 0 && <tr><td colSpan={9} className="px-3 py-6 text-sm text-slate-500">{parZone ? 'Aucune zone pour cette sélection.' : 'Aucun collaborateur pour cette sélection.'}</td></tr>}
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
        <p className="mt-4 text-xs text-slate-500">{parZone
          ? 'Objectif = objectif de la zone. Réalisé = fiches validées enregistrées dans la zone (zone figée à la saisie, même si l’agent a changé de zone depuis). « Sans zone » = fiches antérieures à l’enregistrement de la zone. « Autres écarts » = manquant + surplus restants.'
          : 'Objectif = somme des objectifs des zones de l’agent. Réalisé = fiches validées de la période. « Autres écarts » = manquant + surplus restants.'}</p>
      </section>
    </>}
  </div>
}
