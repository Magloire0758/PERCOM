'use client'
import { Fragment, useState } from 'react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatNumber, todayLome } from '@/lib/agent-reporting'
import { NetworkState } from './NetworkWorkspace'
import AgentExportButtons from './AgentExportButtons'
import { networkPanel as panel, networkInput as input, type Directory } from './network-ui'

export const ZONE_INDICATORS = [
  ['cible_montant_smart', 'Collecte', true],
  ['cible_commissions', 'Commission', true],
  ['cible_adhesions', 'Adhésion Tontine', false],
  ['cible_reactivations_nb', 'Réactivation', false],
  ['cible_comptes_dat', 'Ouverture de compte', false],
  ['cible_depot_pe', 'Plan Épargne', true],
  ['cible_assurances_nb', 'Assurances', false],
] as const
const INDICATORS = ZONE_INDICATORS

// Objectifs O1 : collaborateurs intervenus dans une zone (zone figée des fiches) et leur part du réalisé.
export type Intervenant = { agent_id: string; prenom: string; nom: string; realise: number; nb_fiches: number; part: number | null }
// Objectifs O1 : contribution d'un collaborateur à chaque zone travaillée sur la période.
export type Contribution = { zone_id: string; zone_nom: string; zone_numero: number | null; realise: number; nb_fiches: number; realise_zone: number; objectif_zone: number; part: number | null; taux_zone: number | null }

// Vue collaborateur : agent_id/prenom/nom/zones. Vue zone : zone_id/zone_nom/zone_numero/collaborateurs/nb_fiches.
type Ligne = {
  agent_id?: string; prenom?: string; nom?: string; zones?: string[]; contributions?: Contribution[]
  zone_id?: string | null; zone_nom?: string; zone_numero?: number | null; collaborateurs?: string[]; intervenants?: Intervenant[]; nb_fiches?: number
  agence_nom: string | null; objectif: number; realise: number; taux: number | null; ecart: number; autres_ecarts: number; nb_regularisations: number
}
type Vue = 'collaborateur' | 'zone'
type Board = { ok: true; champ: string; periodicite: string; groupement?: Vue; lignes: Ligne[]; total: { objectif: number; realise: number; ecart: number; taux: number | null } }

const pct = (v: number | null | undefined) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + ' %'
const tauxColor = (v: number | null | undefined) => v === null || v === undefined ? 'text-slate-400' : v >= 100 ? 'text-emerald-700' : v >= 70 ? 'text-blue-700' : 'text-amber-700'

function PartBar({ value }: { value: number | null }) {
  const width = Math.max(0, Math.min(100, Number(value ?? 0)))
  return <span className="inline-flex items-center gap-2">
    <span className="h-1.5 w-20 overflow-hidden rounded-full bg-slate-200" aria-hidden="true"><span className="block h-full rounded-full bg-blue-600" style={{ width: `${width}%` }} /></span>
    <span className="tabular-nums">{pct(value)}</span>
  </span>
}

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
  const [vueChoisie, setVue] = useState<Vue>('zone')
  const [ouverts, setOuverts] = useState<Set<string>>(new Set())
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
  const lignes = rpc.data?.lignes ?? []
  // Avant la migration O1, la RPC ne renvoie ni intervenants ni contributions : on garde l'ancien affichage.
  const avecIntervenants = parZone && lignes.some(l => Array.isArray(l.intervenants))
  const vueContributions = !parZone && lignes.some(l => Array.isArray(l.contributions))

  const fmt = (v: number | null | undefined) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + (money ? ' F' : '')
  const teams = directory.teams.filter(t => !agence || t.agence_id === agence)
  const members = directory.members.filter(m => (!agence || m.agence_id === agence) && (!equipe || m.equipe_id === equipe) && ['agent', 'chef'].includes(m.role))
  const basculer = (key: string) => setOuverts(prev => { const next = new Set(prev); if (next.has(key)) next.delete(key); else next.add(key); return next })
  const zonesTravaillees = new Set(lignes.flatMap(l => (l.contributions || []).map(c => c.zone_id))).size
  const collaborateursActifs = lignes.filter(l => (l.contributions || []).length > 0 || Number(l.realise) > 0).length

  const libellePeriode = periodicite === 'journalier' ? `jour du ${jour}` : periodicite === 'annuel' ? `année ${year}` : `mois ${month}`

  return <div className="space-y-5">
    <section className={panel}>
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h2 className="text-xl font-bold">{titre || 'Tableau de bord des objectifs'}</h2>
          <p className="mt-2 text-sm text-slate-500">{description || 'Objectifs par zone en vigueur sur la période choisie, comparés au réalisé des fiches validées. Jour = mensuel ÷ 20 · Année = somme des 12 mois.'}</p>
        </div>
        <div className="flex flex-wrap items-center gap-3">
          {!vueFixe && <div role="group" aria-label="Vue du tableau" className="flex rounded-xl border border-slate-200 p-1">
            {([['zone', 'Par zone'], ['collaborateur', 'Par collaborateur']] as const).map(([id, label]) =>
              <button key={id} type="button" aria-pressed={vue === id} onClick={() => { setVue(id); setOuverts(new Set()) }}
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
      {vueContributions
        ? <div className="grid gap-3 sm:grid-cols-3">
          <article className={panel}><p className="text-xs text-slate-500">Réalisé total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(rpc.data.total.realise)}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Collaborateurs ayant contribué</p><p className="mt-2 text-2xl font-bold tabular-nums">{collaborateursActifs}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Zones travaillées</p><p className="mt-2 text-2xl font-bold tabular-nums">{zonesTravaillees}</p></article>
        </div>
        : <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
          <article className={panel}><p className="text-xs text-slate-500">Objectif total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(rpc.data.total.objectif)}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Réalisé total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(rpc.data.total.realise)}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Taux global</p><p className={'mt-2 text-2xl font-bold tabular-nums ' + tauxColor(rpc.data.total.taux)}>{pct(rpc.data.total.taux)}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Reste à réaliser</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(Math.max(0, Number(rpc.data.total.ecart)))}</p></article>
        </div>}

      <section className={panel + ' min-w-0'}>
        <div className="overflow-x-auto">
          {vueContributions ? <ContributionsTable lignes={lignes} ouverts={ouverts} basculer={basculer} fmt={fmt} total={rpc.data.total.realise} />
            : <table className="w-full text-left text-sm">
              <thead><tr>
                {['Zone', 'Agence', parZone ? (avecIntervenants ? 'Intervenants (part du réalisé)' : 'Collaborateurs affectés') : 'Collaborateur'].map(h => <th key={h} className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">{h}</th>)}
                {['Objectif', 'Réalisé', 'Taux', 'Écart', 'Autres écarts', 'Régul.'].map(h => <th key={h} className="whitespace-nowrap border-b px-3 py-3 text-right text-xs font-semibold text-slate-500">{h}</th>)}
              </tr></thead>
              <tbody>
                {lignes.map(l => {
                  const key = parZone ? (l.zone_id ?? 'sans-zone') : (l.agent_id ?? '')
                  const ouvert = ouverts.has(key)
                  const intervenants = l.intervenants || []
                  return <Fragment key={key}>
                    <tr className={'border-b border-slate-100 hover:bg-slate-50' + (parZone && !l.zone_id ? ' bg-slate-50 italic' : '')}>
                      {parZone ? <>
                        <td className="px-3 py-3"><strong>{l.zone_id ? `${l.zone_nom} #${l.zone_numero}` : 'Sans zone'}</strong>{!!l.nb_fiches && <span className="ml-2 text-xs text-slate-400">{l.nb_fiches} fiche(s)</span>}</td>
                        <td className="px-3 py-3 text-xs">{l.agence_nom || '—'}</td>
                        <td className="px-3 py-3 text-xs text-slate-600">
                          {avecIntervenants
                            ? intervenants.length
                              ? <button type="button" aria-expanded={ouvert} onClick={() => basculer(key)} className="text-left hover:text-blue-700">
                                {intervenants.slice(0, 3).map(i => `${i.prenom} ${i.nom} · ${pct(i.part)}`).join(', ')}
                                {intervenants.length > 3 && ` +${intervenants.length - 3}`}
                                <span className="ml-2 font-semibold text-blue-700">{ouvert ? 'Masquer' : 'Détail'}</span>
                              </button>
                              : <span className="text-amber-700">Aucune fiche sur la période</span>
                            : l.collaborateurs?.length ? l.collaborateurs.join(', ') : <span className="text-amber-700">Aucun</span>}
                          {avecIntervenants && l.zone_id && !!l.collaborateurs?.length && <span className="mt-1 block text-[11px] text-slate-400">Affectés : {l.collaborateurs.join(', ')}</span>}
                        </td>
                      </> : <>
                        <td className="px-3 py-3 text-xs text-slate-500">{l.zones?.length ? l.zones.join(', ') : <span className="text-amber-700">—</span>}</td>
                        <td className="px-3 py-3 text-xs">{l.agence_nom || '—'}</td>
                        <td className="px-3 py-3"><strong>{l.prenom} {l.nom}</strong></td>
                      </>}
                      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.objectif)}</td>
                      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.realise)}</td>
                      <td className={'whitespace-nowrap px-3 py-3 text-right font-semibold tabular-nums ' + tauxColor(l.taux)}>{pct(l.taux)}</td>
                      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(l.ecart)}</td>
                      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{formatNumber(Number(l.autres_ecarts))} F</td>
                      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{l.nb_regularisations}</td>
                    </tr>
                    {ouvert && intervenants.length > 0 && <tr className="border-b border-slate-100 bg-slate-50/70">
                      <td colSpan={9} className="px-3 py-3">
                        <table className="w-full max-w-3xl text-left text-xs">
                          <thead><tr className="text-slate-500">
                            <th className="px-2 py-1.5 font-semibold">Collaborateur</th>
                            <th className="px-2 py-1.5 text-right font-semibold">Fiches</th>
                            <th className="px-2 py-1.5 text-right font-semibold">Réalisé</th>
                            <th className="px-2 py-1.5 font-semibold">Part du réalisé de la zone</th>
                          </tr></thead>
                          <tbody>{intervenants.map(i => <tr key={i.agent_id} className="border-t border-slate-200">
                            <td className="px-2 py-1.5 font-medium text-slate-800">{i.prenom} {i.nom}</td>
                            <td className="px-2 py-1.5 text-right tabular-nums">{i.nb_fiches}</td>
                            <td className="px-2 py-1.5 text-right tabular-nums">{fmt(i.realise)}</td>
                            <td className="px-2 py-1.5"><PartBar value={i.part} /></td>
                          </tr>)}</tbody>
                        </table>
                      </td>
                    </tr>}
                  </Fragment>
                })}
                {lignes.length === 0 && <tr><td colSpan={9} className="px-3 py-6 text-sm text-slate-500">{parZone ? 'Aucune zone pour cette sélection.' : 'Aucun collaborateur pour cette sélection.'}</td></tr>}
              </tbody>
              {lignes.length > 0 && <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
                <td className="px-3 py-3">Total</td><td className="px-3 py-3" /><td className="px-3 py-3" />
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(rpc.data.total.objectif)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(rpc.data.total.realise)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{pct(rpc.data.total.taux)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(rpc.data.total.ecart)}</td>
                <td className="px-3 py-3" /><td className="px-3 py-3" />
              </tr></tfoot>}
            </table>}
        </div>
        <p className="mt-4 text-xs text-slate-500">{parZone
          ? `Objectif = objectif de la zone en vigueur sur le ${libellePeriode} (si l’objectif a changé en cours de mois, chaque version compte au prorata de ses jours). Réalisé = fiches validées enregistrées dans la zone (zone figée à la saisie). Part = réalisé du collaborateur ÷ réalisé de la zone. « Sans zone » = fiches antérieures à l’enregistrement de la zone.`
          : vueContributions
            ? `Pas d’objectif individuel : chaque collaborateur est comparé à l’objectif des zones où il a travaillé sur le ${libellePeriode}. Part = son réalisé ÷ réalisé total de la zone (tous collaborateurs).`
            : 'Objectif = somme des objectifs des zones de l’agent. Réalisé = fiches validées de la période. « Autres écarts » = manquant + surplus restants.'}</p>
      </section>
    </>}
  </div>
}

function ContributionsTable({ lignes, ouverts, basculer, fmt, total }: { lignes: Ligne[]; ouverts: Set<string>; basculer: (key: string) => void; fmt: (v: number | null | undefined) => string; total: number }) {
  return <table className="w-full text-left text-sm">
    <thead><tr>
      {['Collaborateur', 'Agence'].map(h => <th key={h} className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">{h}</th>)}
      <th className="whitespace-nowrap border-b px-3 py-3 text-right text-xs font-semibold text-slate-500">Réalisé</th>
      <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">Zones travaillées · part du réalisé de la zone</th>
      {['Autres écarts', 'Régul.'].map(h => <th key={h} className="whitespace-nowrap border-b px-3 py-3 text-right text-xs font-semibold text-slate-500">{h}</th>)}
    </tr></thead>
    <tbody>
      {lignes.map(l => {
        const key = l.agent_id ?? ''
        const ouvert = ouverts.has(key)
        const contributions = l.contributions || []
        return <Fragment key={key}>
          <tr className="border-b border-slate-100 hover:bg-slate-50">
            <td className="px-3 py-3"><strong>{l.prenom} {l.nom}</strong></td>
            <td className="px-3 py-3 text-xs">{l.agence_nom || '—'}</td>
            <td className="whitespace-nowrap px-3 py-3 text-right font-semibold tabular-nums">{fmt(l.realise)}</td>
            <td className="px-3 py-3 text-xs text-slate-600">
              {contributions.length
                ? <button type="button" aria-expanded={ouvert} onClick={() => basculer(key)} className="text-left hover:text-blue-700">
                  {contributions.map(c => `${c.zone_nom} #${c.zone_numero ?? ''} · ${pct(c.part)}`).join(', ')}
                  <span className="ml-2 font-semibold text-blue-700">{ouvert ? 'Masquer' : 'Détail'}</span>
                </button>
                : <span className="text-amber-700">Aucune fiche en zone sur la période</span>}
            </td>
            <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{formatNumber(Number(l.autres_ecarts))} F</td>
            <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{l.nb_regularisations}</td>
          </tr>
          {ouvert && contributions.length > 0 && <tr className="border-b border-slate-100 bg-slate-50/70">
            <td colSpan={6} className="px-3 py-3"><ContributionsDetail contributions={contributions} fmt={fmt} /></td>
          </tr>}
        </Fragment>
      })}
      {lignes.length === 0 && <tr><td colSpan={6} className="px-3 py-6 text-sm text-slate-500">Aucun collaborateur pour cette sélection.</td></tr>}
    </tbody>
    {lignes.length > 0 && <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
      <td className="px-3 py-3">Total</td><td className="px-3 py-3" />
      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(total)}</td>
      <td className="px-3 py-3" /><td className="px-3 py-3" /><td className="px-3 py-3" />
    </tr></tfoot>}
  </table>
}

export function ContributionsDetail({ contributions, fmt, dark = false }: { contributions: Contribution[]; fmt: (v: number | null | undefined) => string; dark?: boolean }) {
  const sub = dark ? 'text-slate-400' : 'text-slate-500'
  const line = dark ? 'border-slate-700' : 'border-slate-200'
  return <table className="w-full text-left text-xs">
    <thead><tr className={sub}>
      <th className="px-2 py-1.5 font-semibold">Zone</th>
      <th className="px-2 py-1.5 text-right font-semibold">Fiches</th>
      <th className="px-2 py-1.5 text-right font-semibold">Réalisé</th>
      <th className="px-2 py-1.5 font-semibold">Part dans la zone</th>
      <th className="px-2 py-1.5 text-right font-semibold">Réalisé zone</th>
      <th className="px-2 py-1.5 text-right font-semibold">Objectif zone</th>
      <th className="px-2 py-1.5 text-right font-semibold">Taux zone</th>
    </tr></thead>
    <tbody>{contributions.map(c => <tr key={c.zone_id} className={'border-t ' + line}>
      <td className="px-2 py-1.5 font-medium">{c.zone_nom} #{c.zone_numero ?? ''}</td>
      <td className="px-2 py-1.5 text-right tabular-nums">{c.nb_fiches}</td>
      <td className="px-2 py-1.5 text-right tabular-nums">{fmt(c.realise)}</td>
      <td className="px-2 py-1.5"><PartBar value={c.part} /></td>
      <td className="px-2 py-1.5 text-right tabular-nums">{fmt(c.realise_zone)}</td>
      <td className="px-2 py-1.5 text-right tabular-nums">{Number(c.objectif_zone) > 0 ? fmt(c.objectif_zone) : <span className={sub}>Sans objectif</span>}</td>
      <td className={'px-2 py-1.5 text-right font-semibold tabular-nums ' + tauxColor(c.taux_zone)}>{pct(c.taux_zone)}</td>
    </tr>)}</tbody>
  </table>
}
