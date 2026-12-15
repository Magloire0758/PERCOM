'use client'
import { Fragment, useState } from 'react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatNumber, todayLome } from '@/lib/agent-reporting'
import { NetworkState } from './NetworkWorkspace'
import AgentExportButtons from './AgentExportButtons'
import { SortTh, trier, useTri, type Tri } from './SortableTh'
import { networkPanel as panel, networkInput as input, type Directory } from './network-ui'

export const ZONE_INDICATORS = [
  ['cible_montant_smart', 'Collecté', true],
  ['cible_commissions', 'Commission', true],
  ['cible_adhesions', 'Adhésion Tontine', false],
  ['cible_reactivations_nb', 'Réactivation', false],
  ['cible_comptes_dat', 'Ouverture de compte', false],
  ['cible_depot_pe', 'Plan Épargne', true],
  ['cible_assurances_nb', 'Assurances', false],
] as const
const INDICATORS = ZONE_INDICATORS

// Objectifs O1 : collaborateurs intervenus dans une zone (zone figée des fiches) et leur part du réalisé.
export type Intervenant = { agent_id: string; prenom: string; nom: string; realise: number; nb_fiches: number; part: number | null; actif?: boolean }
// Objectifs O1 : contribution d'un collaborateur à chaque zone travaillée sur la période.
export type Contribution = { zone_id: string; zone_nom: string; zone_numero: number | null; realise: number; nb_fiches: number; realise_zone: number; objectif_zone: number; part: number | null; taux_zone: number | null; zone_actif?: boolean }

// Vue collaborateur : agent_id/prenom/nom/zones. Vue zone : zone_id/zone_nom/zone_numero/collaborateurs/nb_fiches.
type Ligne = {
  agent_id?: string; prenom?: string; nom?: string; zones?: string[]; contributions?: Contribution[]; actif?: boolean
  zone_id?: string | null; zone_nom?: string; zone_numero?: number | null; collaborateurs?: string[]; intervenants?: Intervenant[]; nb_fiches?: number
  zone_actif?: boolean | null; agence_actif?: boolean | null; agence_id?: string | null
  agence_nom: string | null; objectif: number; realise: number; taux: number | null; ecart: number; autres_ecarts: number; nb_regularisations: number
}
type Vue = 'collaborateur' | 'zone' | 'agence'
type Etat = 'tous' | 'actifs' | 'inactifs'
type Total = { objectif: number; realise: number; ecart: number; taux: number | null }
// Lot R3 : colonnes triables (croissant / décroissant).
type CleTri = 'zone' | 'agence' | 'etat' | 'personnes' | 'zones' | 'objectif' | 'realise' | 'taux' | 'ecart' | 'autres' | 'regul'
const NUMERIQUES: [CleTri, string][] = [['objectif', 'Objectif'], ['realise', 'Réalisé'], ['taux', 'Taux'], ['ecart', 'Écart'], ['autres', 'Autres écarts'], ['regul', 'Régul.']]
const etatTri = (v: boolean | null | undefined) => v === null || v === undefined ? null : v ? 'Actif' : 'Inactif'
function valeurNumerique(l: { objectif: number; realise: number; taux: number | null; ecart: number; autres_ecarts: number; nb_regularisations: number }, cle: CleTri) {
  switch (cle) {
    case 'objectif': return Number(l.objectif)
    case 'realise': return Number(l.realise)
    case 'taux': return l.taux === null || l.taux === undefined ? null : Number(l.taux)
    case 'ecart': return Number(l.ecart)
    case 'autres': return Number(l.autres_ecarts)
    case 'regul': return Number(l.nb_regularisations)
    default: return undefined
  }
}
type Board = { ok: true; champ: string; periodicite: string; groupement?: 'collaborateur' | 'zone'; lignes: Ligne[]; total: { objectif: number; realise: number; ecart: number; taux: number | null } }

const pct = (v: number | null | undefined) => v === null || v === undefined ? '—' : formatNumber(Number(v)) + ' %'
const tauxColor = (v: number | null | undefined) => v === null || v === undefined ? 'text-slate-400' : v >= 100 ? 'text-emerald-700' : v >= 70 ? 'text-blue-700' : 'text-amber-700'

// Retours RI : état actif / inactif (zone, agence, collaborateur). Absent avant la migration R1 → « — ».
export function EtatBadge({ actif, dark = false }: { actif: boolean | null | undefined; dark?: boolean }) {
  if (actif === null || actif === undefined) return <span className="text-slate-400">—</span>
  return actif
    ? <span className={'inline-flex rounded-full px-2 py-0.5 text-xs font-semibold ' + (dark ? 'bg-emerald-900/40 text-emerald-300' : 'bg-emerald-50 text-emerald-700')}>Actif</span>
    : <span className={'inline-flex rounded-full px-2 py-0.5 text-xs font-semibold ' + (dark ? 'bg-slate-700 text-slate-300' : 'bg-slate-200 text-slate-600')}>Inactif</span>
}

function totaliser(lignes: Ligne[]): Total {
  const objectif = lignes.reduce((s, l) => s + Number(l.objectif || 0), 0)
  const realise = lignes.reduce((s, l) => s + Number(l.realise || 0), 0)
  return { objectif, realise, ecart: objectif - realise, taux: objectif > 0 ? Math.round(realise / objectif * 1000) / 10 : null }
}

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
  const [etat, setEtat] = useState<Etat>('tous')
  const { tri, basculer: trierPar, setTri } = useTri<CleTri>()
  const vue = vueFixe ?? vueChoisie

  const dateReference = periodicite === 'journalier' ? jour : periodicite === 'annuel' ? `${year}-01-01` : `${month}-01`
  const valid = /^\d{4}-\d{2}-\d{2}$/.test(dateReference) && Number.isFinite(Date.parse(dateReference))
  const money = INDICATORS.find(i => i[0] === champ)![2]
  const rpc = useTeamRpc<Board>('objectifs_tableau_bord_zone', {
    p_champ: champ, p_periodicite: periodicite, p_date_reference: dateReference,
    p_agence_id: agence || null, p_equipe_id: equipe || null, p_agent_id: agent || null,
    p_inclure_bloques: !excludeBlocked, p_statuts: ['validee'],
    // Envoyé seulement en vue zone : la vue collaborateur reste compatible avec la RPC v2.
    ...(vue !== 'collaborateur' ? { p_groupement: 'zone' } : {}),
  }, valid)
  const parZone = rpc.data?.groupement === 'zone'
  const toutesLignes = rpc.data?.lignes ?? []
  const avecEtat = toutesLignes.some(l => typeof (parZone ? l.zone_actif : l.actif) === 'boolean')
  // Filtre d'état : zone (vues zone / agence) ou collaborateur. « Sans zone » n'a pas d'état.
  const lignes = etat === 'tous' || !avecEtat ? toutesLignes
    : toutesLignes.filter(l => (parZone ? l.zone_actif : l.actif) === (etat === 'actifs'))
  const total: Total = rpc.data ? (etat === 'tous' || !avecEtat ? rpc.data.total : totaliser(lignes)) : { objectif: 0, realise: 0, ecart: 0, taux: null }
  const parAgence = vue === 'agence' && parZone
  // Avant la migration O1, la RPC ne renvoie ni intervenants ni contributions : on garde l'ancien affichage.
  const avecIntervenants = parZone && lignes.some(l => Array.isArray(l.intervenants))
  const vueContributions = !parZone && lignes.some(l => Array.isArray(l.contributions))
  // Retours RI : pas de colonne « État » pour les zones (une zone inactive est signalée à côté de son nom).
  const avecEtatColonne = avecEtat && !parZone
  const valeurLigne = (l: Ligne, cle: CleTri): string | number | null | undefined => {
    switch (cle) {
      case 'zone': return parZone ? (l.zone_id ? `${String(l.zone_numero ?? 0).padStart(4, '0')} ${l.zone_nom ?? ''} ${l.agence_nom ?? ''}` : null) : (l.zones || []).join(', ')
      case 'agence': return l.agence_nom
      case 'etat': return etatTri(l.actif)
      case 'personnes': return parZone ? (avecIntervenants ? (l.intervenants || []).length : (l.collaborateurs || []).length) : `${l.nom ?? ''} ${l.prenom ?? ''}`
      case 'zones': return (l.contributions || []).length
      default: return valeurNumerique(l, cle)
    }
  }
  const lignesTriees = (() => {
    const triees = trier(lignes, tri, valeurLigne)
    return parZone ? [...triees.filter(l => l.zone_id), ...triees.filter(l => !l.zone_id)] : triees
  })()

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
            {([['zone', 'Par zone'], ['agence', 'Par agence'], ['collaborateur', 'Par collaborateur']] as const).map(([id, label]) =>
              <button key={id} type="button" aria-pressed={vue === id} onClick={() => { setVue(id); setOuverts(new Set()); setTri(null) }}
                className={'rounded-lg px-3 py-2 text-sm font-semibold ' + (vue === id ? 'bg-blue-700 text-white' : 'text-slate-600 hover:bg-slate-100')}>{label}</button>)}
          </div>}
          <AgentExportButtons disabled={!rpc.data || rpc.busy || !valid} target={{ type: 'tableau_bord_zone', champ, periodicite, dateReference, agenceId: agence || null, equipeId: equipe || null, membreId: agent || null, inclureBloques: !excludeBlocked, groupement: vue === 'collaborateur' ? 'collaborateur' : 'zone' }} />
        </div>
      </div>
      <div className="mt-5 grid gap-3 sm:grid-cols-2 xl:grid-cols-6">
        <label className="text-sm font-medium text-slate-600">Indicateur
          <select aria-label="Indicateur" className={input + ' mt-1'} value={champ} onChange={e => setChamp(e.target.value as typeof champ)}>
            {INDICATORS.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
          </select>
        </label>
        <label className="text-sm font-medium text-slate-600">Période
          <select aria-label="Période" className={input + ' mt-1'} value={periodicite} onChange={e => setPeriodicite(e.target.value as typeof periodicite)}>
            <option value="journalier">Jour</option><option value="mensuel">Mois</option><option value="annuel">Année</option>
          </select>
        </label>
        {periodicite === 'journalier' ? <label className="text-sm font-medium text-slate-600">Jour
          <input aria-label="Jour" type="date" className={input + ' mt-1'} value={jour} onChange={e => setJour(e.target.value)} />
        </label> : periodicite === 'annuel' ? <label className="text-sm font-medium text-slate-600">Année
          <input aria-label="Année" type="number" min="2000" max="2100" className={input + ' mt-1'} value={year} onChange={e => setYear(e.target.value)} />
        </label> : <label className="text-sm font-medium text-slate-600">Mois
          <input aria-label="Mois" type="month" className={input + ' mt-1'} value={month} onChange={e => setMonth(e.target.value)} />
        </label>}
        {!vueFixe && <><label className="text-sm font-medium text-slate-600">Agence
          <select aria-label="Agence" className={input + ' mt-1'} value={agence} onChange={e => { setAgence(e.target.value); setEquipe(''); setAgent('') }}>
            <option value="">Toutes</option>{directory.agencies.map(a => <option key={a.id} value={a.id}>{a.nom}</option>)}
          </select>
        </label>
        <label className="text-sm font-medium text-slate-600">Équipe
          <select aria-label="Équipe" className={input + ' mt-1'} value={equipe} onChange={e => { setEquipe(e.target.value); setAgent('') }}>
            <option value="">Toutes</option>{teams.map(t => <option key={t.id} value={t.id}>{t.nom}</option>)}
          </select>
        </label>
        <label className="text-sm font-medium text-slate-600">Collaborateur
          <select aria-label="Collaborateur" className={input + ' mt-1'} value={agent} onChange={e => setAgent(e.target.value)}>
            <option value="">Tous</option>{members.map(m => <option key={m.id} value={m.id}>{m.prenom} {m.nom}{m.role === 'chef' ? ' · Chef' : ''}</option>)}
          </select>
        </label></>}
      </div>
      <div className="mt-4 flex flex-wrap items-center gap-x-6 gap-y-3">
        <label className="flex items-center gap-2 text-sm text-slate-600"><input type="checkbox" checked={excludeBlocked} onChange={e => setExcludeBlocked(e.target.checked)} />Exclure les comptes bloqués des calculs</label>
        <div role="group" aria-label="État" className="flex items-center gap-2 text-sm text-slate-600"><span className="font-medium">{vue === 'collaborateur' ? 'Collaborateurs' : 'Zones'} :</span>
          <div className="flex rounded-lg border border-slate-200 p-0.5">{([['tous', 'Tous'], ['actifs', 'Actifs'], ['inactifs', 'Inactifs']] as const).map(([id, label]) =>
            <button key={id} type="button" aria-pressed={etat === id} onClick={() => setEtat(id)} className={'rounded-md px-2.5 py-1 text-xs font-semibold ' + (etat === id ? 'bg-blue-700 text-white' : 'text-slate-600 hover:bg-slate-100')}>{label}</button>)}</div>
        </div>
      </div>
    </section>

    {!valid && <p role="alert" className="text-red-700">Période invalide.</p>}
    <NetworkState {...rpc} />

    {rpc.data && <>
      {vueContributions
        ? <div className="grid gap-3 sm:grid-cols-3">
          <article className={panel}><p className="text-xs text-slate-500">Réalisé total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(total.realise)}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Collaborateurs ayant contribué</p><p className="mt-2 text-2xl font-bold tabular-nums">{collaborateursActifs}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Zones travaillées</p><p className="mt-2 text-2xl font-bold tabular-nums">{zonesTravaillees}</p></article>
        </div>
        : <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
          <article className={panel}><p className="text-xs text-slate-500">Objectif total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(total.objectif)}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Réalisé total</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(total.realise)}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Taux global</p><p className={'mt-2 text-2xl font-bold tabular-nums ' + tauxColor(total.taux)}>{pct(total.taux)}</p></article>
          <article className={panel}><p className="text-xs text-slate-500">Reste à réaliser</p><p className="mt-2 text-2xl font-bold tabular-nums">{fmt(Math.max(0, Number(total.ecart)))}</p></article>
        </div>}

      <section className={panel + ' min-w-0'}>
        <div className="overflow-x-auto">
          {vueContributions ? <ContributionsTable lignes={lignesTriees} ouverts={ouverts} basculer={basculer} fmt={fmt} total={total.realise} avecEtat={avecEtat} tri={tri} onTri={trierPar} />
            : parAgence ? <AgencesTable lignes={lignes} ouverts={ouverts} basculer={basculer} fmt={fmt} total={total} avecEtat={avecEtat} tri={tri} onTri={trierPar} />
            : <table className="w-full text-left text-sm">
              <thead><tr>
                <SortTh label={parZone ? 'Zone' : 'Zones'} cle="zone" tri={tri} onTri={trierPar} />
                <SortTh label="Agence" cle="agence" tri={tri} onTri={trierPar} />
                {avecEtatColonne && <SortTh label="État" cle="etat" tri={tri} onTri={trierPar} />}
                <SortTh label={parZone ? (avecIntervenants ? 'Intervenants (part du réalisé)' : 'Collaborateurs affectés') : 'Collaborateur'} cle="personnes" tri={tri} onTri={trierPar}
                  title={parZone ? 'Trier par nombre de collaborateurs' : undefined} />
                {NUMERIQUES.map(([cle, label]) => <SortTh key={cle} label={label} cle={cle} tri={tri} onTri={trierPar} align="right" />)}
              </tr></thead>
              <tbody>
                {lignesTriees.map(l => {
                  const key = parZone ? (l.zone_id ?? 'sans-zone') : (l.agent_id ?? '')
                  const ouvert = ouverts.has(key)
                  const intervenants = l.intervenants || []
                  return <Fragment key={key}>
                    <tr className={'border-b border-slate-100 hover:bg-slate-50' + (parZone && !l.zone_id ? ' bg-slate-50 italic' : '')}>
                      {parZone ? <>
                        <td className="px-3 py-3"><strong>{l.zone_id ? `${l.zone_nom} #${l.zone_numero}` : 'Sans zone'}</strong>{l.zone_actif === false && <span className="ml-2 rounded bg-slate-200 px-1.5 py-0.5 text-[10px] font-semibold text-slate-600">Inactive</span>}{!!l.nb_fiches && <span className="ml-2 text-xs text-slate-400">{l.nb_fiches} fiche(s)</span>}</td>
                        <td className="px-3 py-3 text-xs">{l.agence_nom || '—'}{l.agence_actif === false && <span className="ml-1 text-slate-400">(inactive)</span>}</td>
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
                        {avecEtatColonne && <td className="px-3 py-3"><EtatBadge actif={l.actif} /></td>}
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
                      <td colSpan={avecEtatColonne ? 10 : 9} className="px-3 py-3">
                        <table className="w-full max-w-3xl text-left text-xs">
                          <thead><tr className="text-slate-500">
                            <th className="px-2 py-1.5 font-semibold">Collaborateur</th>
                            <th className="px-2 py-1.5 text-right font-semibold">Fiches</th>
                            <th className="px-2 py-1.5 text-right font-semibold">Réalisé</th>
                            <th className="px-2 py-1.5 font-semibold">Part du réalisé de la zone</th>
                          </tr></thead>
                          <tbody>{intervenants.map(i => <tr key={i.agent_id} className="border-t border-slate-200">
                            <td className="px-2 py-1.5 font-medium text-slate-800">{i.prenom} {i.nom}{i.actif === false && <span className="ml-2"><EtatBadge actif={false} /></span>}</td>
                            <td className="px-2 py-1.5 text-right tabular-nums">{i.nb_fiches}</td>
                            <td className="px-2 py-1.5 text-right tabular-nums">{fmt(i.realise)}</td>
                            <td className="px-2 py-1.5"><PartBar value={i.part} /></td>
                          </tr>)}</tbody>
                        </table>
                      </td>
                    </tr>}
                  </Fragment>
                })}
                {lignes.length === 0 && <tr><td colSpan={avecEtatColonne ? 10 : 9} className="px-3 py-6 text-sm text-slate-500">{parZone ? 'Aucune zone pour cette sélection.' : 'Aucun collaborateur pour cette sélection.'}</td></tr>}
              </tbody>
              {lignes.length > 0 && <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
                <td className="px-3 py-3">Total</td><td className="px-3 py-3" /><td className="px-3 py-3" />{avecEtatColonne && <td className="px-3 py-3" />}
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(total.objectif)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(total.realise)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{pct(total.taux)}</td>
                <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(total.ecart)}</td>
                <td className="px-3 py-3" /><td className="px-3 py-3" />
              </tr></tfoot>}
            </table>}
        </div>
        <p className="mt-4 text-xs text-slate-500">{parAgence
          ? `Objectif de l’agence = somme des objectifs de ses zones en vigueur sur le ${libellePeriode}. Réalisé = fiches validées enregistrées dans ses zones. Ouvrir une agence pour voir le détail par zone.`
          : parZone
          ? `Objectif = objectif de la zone en vigueur sur le ${libellePeriode} (si l’objectif a changé en cours de mois, chaque version compte au prorata de ses jours). Réalisé = fiches validées enregistrées dans la zone (zone figée à la saisie). Part = réalisé du collaborateur ÷ réalisé de la zone. « Sans zone » = fiches antérieures à l’enregistrement de la zone.`
          : vueContributions
            ? `Pas d’objectif individuel : chaque collaborateur est comparé à l’objectif des zones où il a travaillé sur le ${libellePeriode}. Part = son réalisé ÷ réalisé total de la zone (tous collaborateurs).`
            : 'Objectif = somme des objectifs des zones de l’agent. Réalisé = fiches validées de la période. « Autres écarts » = manquant + surplus restants.'}</p>
      </section>
    </>}
  </div>
}

function ContributionsTable({ lignes, ouverts, basculer, fmt, total, avecEtat, tri, onTri }: { lignes: Ligne[]; ouverts: Set<string>; basculer: (key: string) => void; fmt: (v: number | null | undefined) => string; total: number; avecEtat: boolean; tri: Tri<CleTri>; onTri: (cle: CleTri) => void }) {
  const cols = avecEtat ? 7 : 6
  return <table className="w-full text-left text-sm">
    <thead><tr>
      <SortTh label="Collaborateur" cle="personnes" tri={tri} onTri={onTri} />
      <SortTh label="Agence" cle="agence" tri={tri} onTri={onTri} />
      {avecEtat && <SortTh label="État" cle="etat" tri={tri} onTri={onTri} />}
      <SortTh label="Réalisé" cle="realise" tri={tri} onTri={onTri} align="right" />
      <SortTh label="Zones travaillées · part du réalisé de la zone" cle="zones" tri={tri} onTri={onTri} title="Trier par nombre de zones travaillées" />
      <SortTh label="Autres écarts" cle="autres" tri={tri} onTri={onTri} align="right" />
      <SortTh label="Régul." cle="regul" tri={tri} onTri={onTri} align="right" />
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
            {avecEtat && <td className="px-3 py-3"><EtatBadge actif={l.actif} /></td>}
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
            <td colSpan={cols} className="px-3 py-3"><ContributionsDetail contributions={contributions} fmt={fmt} /></td>
          </tr>}
        </Fragment>
      })}
      {lignes.length === 0 && <tr><td colSpan={cols} className="px-3 py-6 text-sm text-slate-500">Aucun collaborateur pour cette sélection.</td></tr>}
    </tbody>
    {lignes.length > 0 && <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
      <td className="px-3 py-3">Total</td><td className="px-3 py-3" />{avecEtat && <td className="px-3 py-3" />}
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
      <td className="px-2 py-1.5 font-medium">{c.zone_nom} #{c.zone_numero ?? ''}{c.zone_actif === false && <span className="ml-2"><EtatBadge actif={false} dark={dark} /></span>}</td>
      <td className="px-2 py-1.5 text-right tabular-nums">{c.nb_fiches}</td>
      <td className="px-2 py-1.5 text-right tabular-nums">{fmt(c.realise)}</td>
      <td className="px-2 py-1.5"><PartBar value={c.part} /></td>
      <td className="px-2 py-1.5 text-right tabular-nums">{fmt(c.realise_zone)}</td>
      <td className="px-2 py-1.5 text-right tabular-nums">{Number(c.objectif_zone) > 0 ? fmt(c.objectif_zone) : <span className={sub}>Sans objectif</span>}</td>
      <td className={'px-2 py-1.5 text-right font-semibold tabular-nums ' + tauxColor(c.taux_zone)}>{pct(c.taux_zone)}</td>
    </tr>)}</tbody>
  </table>
}

// Retours RI : objectifs par zone puis par agence (somme des zones de l'agence).
function AgencesTable({ lignes, ouverts, basculer, fmt, total, avecEtat, tri, onTri }: { lignes: Ligne[]; ouverts: Set<string>; basculer: (key: string) => void; fmt: (v: number | null | undefined) => string; total: Total; avecEtat: boolean; tri: Tri<CleTri>; onTri: (cle: CleTri) => void }) {
  const groupes = new Map<string, { nom: string; actif: boolean | null | undefined; zones: Ligne[] }>()
  for (const l of lignes) {
    const key = l.zone_id ? (l.agence_id ?? 'sans-agence') : 'sans-zone'
    const g = groupes.get(key) || { nom: l.zone_id ? (l.agence_nom || 'Agence inconnue') : 'Sans zone', actif: l.zone_id ? l.agence_actif : null, zones: [] }
    g.zones.push(l); groupes.set(key, g)
  }
  const cols = avecEtat ? 9 : 8
  const synthese = [...groupes.entries()].map(([key, g]) => {
    const t = totaliser(g.zones)
    return { key, g, t, autres: g.zones.reduce((s, z) => s + Number(z.autres_ecarts || 0), 0), regul: g.zones.reduce((s, z) => s + Number(z.nb_regularisations || 0), 0), nbZones: g.zones.filter(z => z.zone_id).length }
  })
  const triees = trier(synthese, tri, (x, cle) => cle === 'agence' ? x.g.nom : cle === 'etat' ? etatTri(x.g.actif) : cle === 'zones' ? x.nbZones
    : valeurNumerique({ ...x.t, autres_ecarts: x.autres, nb_regularisations: x.regul }, cle))
  const ordonnees = [...triees.filter(x => x.key !== 'sans-zone'), ...triees.filter(x => x.key === 'sans-zone')]
  return <table className="w-full text-left text-sm">
    <thead><tr>
      <SortTh label="Agence" cle="agence" tri={tri} onTri={onTri} />
      {avecEtat && <SortTh label="État" cle="etat" tri={tri} onTri={onTri} />}
      <SortTh label="Zones" cle="zones" tri={tri} onTri={onTri} title="Trier par nombre de zones" />
      {NUMERIQUES.map(([cle, label]) => <SortTh key={cle} label={label} cle={cle} tri={tri} onTri={onTri} align="right" />)}
    </tr></thead>
    <tbody>
      {ordonnees.map(({ key, g, t }) => {
        const ouvert = ouverts.has('agence:' + key)
        const reelles = g.zones.filter(z => z.zone_id)
        const actives = reelles.filter(z => z.zone_actif !== false).length
        return <Fragment key={key}>
          <tr className={'border-b border-slate-100 hover:bg-slate-50' + (key === 'sans-zone' ? ' bg-slate-50 italic' : '')}>
            <td className="px-3 py-3"><button type="button" aria-expanded={ouvert} onClick={() => basculer('agence:' + key)} className="text-left font-bold hover:text-blue-700">{g.nom}<span className="ml-2 text-xs font-semibold text-blue-700">{ouvert ? 'Masquer' : 'Zones'}</span></button></td>
            {avecEtat && <td className="px-3 py-3"><EtatBadge actif={g.actif} /></td>}
            <td className="px-3 py-3 text-xs text-slate-600">{key === 'sans-zone' ? '—' : `${reelles.length} zone(s)${avecEtat && actives < reelles.length ? ` · ${actives} active(s)` : ''}`}</td>
            <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(t.objectif)}</td>
            <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(t.realise)}</td>
            <td className={'whitespace-nowrap px-3 py-3 text-right font-semibold tabular-nums ' + tauxColor(t.taux)}>{pct(t.taux)}</td>
            <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(t.ecart)}</td>
            <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{formatNumber(g.zones.reduce((s, z) => s + Number(z.autres_ecarts || 0), 0))} F</td>
            <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{g.zones.reduce((s, z) => s + Number(z.nb_regularisations || 0), 0)}</td>
          </tr>
          {ouvert && <tr className="border-b border-slate-100 bg-slate-50/70"><td colSpan={cols} className="px-3 py-3">
            <table className="w-full text-left text-xs">
              <thead><tr className="text-slate-500">
                <th className="px-2 py-1.5 font-semibold">Zone</th>
                <th className="px-2 py-1.5 font-semibold">Intervenants</th>
                {['Objectif', 'Réalisé', 'Taux', 'Écart'].map(h => <th key={h} className="px-2 py-1.5 text-right font-semibold">{h}</th>)}
              </tr></thead>
              <tbody>{g.zones.map(z => <tr key={z.zone_id ?? 'sans-zone'} className="border-t border-slate-200">
                <td className="px-2 py-1.5 font-medium text-slate-800">{z.zone_id ? `${z.zone_nom} #${z.zone_numero}` : 'Sans zone'}{z.zone_actif === false && <span className="ml-2 rounded bg-slate-200 px-1.5 py-0.5 text-[10px] font-semibold text-slate-600">Inactive</span>}</td>
                <td className="px-2 py-1.5 text-slate-600">{(z.intervenants || []).map(i => `${i.prenom} ${i.nom} · ${pct(i.part)}`).join(', ') || (z.collaborateurs || []).join(', ') || '—'}</td>
                <td className="px-2 py-1.5 text-right tabular-nums">{fmt(z.objectif)}</td>
                <td className="px-2 py-1.5 text-right tabular-nums">{fmt(z.realise)}</td>
                <td className={'px-2 py-1.5 text-right font-semibold tabular-nums ' + tauxColor(z.taux)}>{pct(z.taux)}</td>
                <td className="px-2 py-1.5 text-right tabular-nums">{fmt(z.ecart)}</td>
              </tr>)}</tbody>
            </table>
          </td></tr>}
        </Fragment>
      })}
      {lignes.length === 0 && <tr><td colSpan={cols} className="px-3 py-6 text-sm text-slate-500">Aucune zone pour cette sélection.</td></tr>}
    </tbody>
    {lignes.length > 0 && <tfoot><tr className="border-t-2 border-slate-300 font-semibold">
      <td className="px-3 py-3">Total</td>{avecEtat && <td className="px-3 py-3" />}<td className="px-3 py-3" />
      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(total.objectif)}</td>
      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(total.realise)}</td>
      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{pct(total.taux)}</td>
      <td className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{fmt(total.ecart)}</td>
      <td className="px-3 py-3" /><td className="px-3 py-3" />
    </tr></tfoot>}
  </table>
}
