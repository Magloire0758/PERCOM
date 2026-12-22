'use client'
import { useState } from 'react'
import { CalendarDays, Coins, FolderPlus, Target, TrendingUp, Users, Wallet, HandCoins } from 'lucide-react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatNumber, monthPeriod, couvertureSousPret, todayLome, type Aggregates, type IntervalReport, type ReportRow } from '@/lib/agent-reporting'
import type { TeamAggregates, TeamReport } from '@/lib/team-reporting'
import { DailyBars, EvolutionChart, INDICS, IndicToggle, KpiCard, TONS, Variation, ton, type Indic, type IndicObjectif } from './DirectionOverview'
import type { Contribution } from './ZoneDashboard'

// Retours RI (lot R1) : tableau de bord commercial pour les agents et les chefs.
// Lot R3 : aligné sur la direction — cartes colorées (collecté, commissions, nb comptes ouverts,
// couverture sous prêt), progression vers l'objectif des zones dans chaque carte, choix de l'indicateur.
// Agent : ses propres chiffres. Chef : les siens ou ceux de son équipe.

type ZoneLigne = { zone_id: string | null; zone_nom?: string; zone_numero?: number | null; objectif: number; realise: number; taux: number | null; intervenants?: { agent_id: string; prenom: string; nom: string; part: number | null }[] }
type ZoneBoard = { ok: true; lignes: ({ agent_id?: string; contributions?: Contribution[] } & ZoneLigne)[]; total: { objectif: number; realise: number; taux: number | null } }
type Classe = { agent_id: string; prenom: string; nom: string; role: string; actif: boolean; nb_fiches: number; smart: number; commission: number; comptes_ouverts: number }
const CHAMPS: Record<Indic, string> = { smart: 'cible_montant_smart', commission: 'cible_commissions', comptes: 'cible_comptes_dat' }
const CLASSE: Record<Indic, 'smart' | 'commission' | 'comptes_ouverts'> = { smart: 'smart', commission: 'commission', comptes: 'comptes_ouverts' }
const CARTES = [['smart', Wallet, 'from-blue-800 to-blue-950 shadow-blue-900/20'], ['commission', Coins, 'from-violet-700 to-indigo-950 shadow-indigo-900/20'], ['comptes', FolderPlus, 'from-emerald-700 to-teal-950 shadow-emerald-900/20']] as const
const unite = (k: Indic, v: number) => `${formatNumber(v)}${INDICS[k].unite ? ' ' + INDICS[k].unite : ''}`

const iso = (d: Date) => d.toISOString().slice(0, 10)
function moisDecale(debut: string, n: number) { const d = new Date(debut + 'T12:00:00Z'); d.setUTCMonth(d.getUTCMonth() + n, 1); return iso(d) }
function finMois(debut: string) { const d = new Date(debut + 'T12:00:00Z'); d.setUTCMonth(d.getUTCMonth() + 1, 0); return iso(d) }
function joursOuvres(debut: string, fin: string) { let n = 0; for (let d = new Date(debut + 'T12:00:00Z'); iso(d) <= fin; d.setUTCDate(d.getUTCDate() + 1)) if (d.getUTCDay() % 6 !== 0) n++; return n }
// Même période du mois précédent (jour du mois borné à la fin du mois précédent), comme le tableau de bord direction.
function periodePrecedente(debut: string, fin: string) {
  const pd = moisDecale(debut, -1), pf = finMois(pd)
  const jour = fin.slice(8, 10), candidat = pd.slice(0, 8) + jour
  return { debut: pd, fin: candidat > pf ? pf : candidat }
}
const somme = (rows: ReportRow[], champ: string, debut: string, fin: string) => rows.reduce((s, r) => { const d = String(r.date).slice(0, 10); return d >= debut && d <= fin ? s + Number(r[champ] || 0) : s }, 0)
const variation = (actuel: number, precedent: number) => precedent > 0 ? Math.round((actuel - precedent) / precedent * 1000) / 10 : null

export default function CommercialOverview({ agentId, equipeId, chef = false, isDark }: { agentId: string; equipeId?: string | null; chef?: boolean; isDark: boolean }) {
  const [scope, setScope] = useState<'moi' | 'equipe'>('moi')
  const [serie, setSerie] = useState<Indic>('smart')
  const equipe = chef && scope === 'equipe' && !!equipeId
  const mois = monthPeriod()
  const debut6 = moisDecale(mois.debut, -5)
  const prec = periodePrecedente(mois.debut, mois.fin)
  const statuts = ['validee']
  const moisLibelle = new Date(mois.debut + 'T12:00:00Z').toLocaleDateString('fr-FR', { month: 'long', year: 'numeric', timeZone: 'UTC' })

  const rapport = useTeamRpc<IntervalReport>('rapport_intervalle', { p_agent_id: agentId, p_date_debut: debut6, p_date_fin: mois.fin, p_statuts: statuts }, !equipe)
  const agregats = useTeamRpc<Aggregates>('agent_agregats', { p_agent_id: agentId, p_date_debut: mois.debut, p_date_fin: mois.fin, p_statuts: statuts }, !equipe)
  const rapportEquipe = useTeamRpc<TeamReport>('rapport_equipe', { p_equipe_id: equipeId, p_date_debut: debut6, p_date_fin: mois.fin, p_statuts: statuts, p_inclure_chef: true }, equipe)
  const agregatsEquipe = useTeamRpc<TeamAggregates>('equipe_agregats', { p_equipe_id: equipeId, p_date_debut: mois.debut, p_date_fin: mois.fin }, equipe)
  const classement = useTeamRpc<{ ok: true; lignes: Classe[] }>('rapport_recapitulatif', { p_date_debut: mois.debut, p_date_fin: mois.fin, p_groupement: 'collaborateur', p_equipe_id: equipeId, p_statuts: statuts }, equipe)
  // Objectifs des zones : un appel par indicateur clé (mêmes paramètres, champ différent).
  const zoneArgs = (k: Indic) => ({
    p_champ: CHAMPS[k], p_periodicite: 'mensuel', p_date_reference: mois.debut,
    p_agence_id: null, p_equipe_id: equipe ? equipeId : null, p_agent_id: equipe ? null : agentId,
    p_inclure_bloques: true, p_statuts: statuts, ...(equipe ? { p_groupement: 'zone' } : {}),
  })
  const zonesSmart = useTeamRpc<ZoneBoard>('objectifs_tableau_bord_zone', zoneArgs('smart'), true)
  const zonesCommission = useTeamRpc<ZoneBoard>('objectifs_tableau_bord_zone', zoneArgs('commission'), true)
  const zonesComptes = useTeamRpc<ZoneBoard>('objectifs_tableau_bord_zone', zoneArgs('comptes'), true)
  const zonesPar: Record<Indic, typeof zonesSmart> = { smart: zonesSmart, commission: zonesCommission, comptes: zonesComptes }

  // Lignes jour par jour (une ligne par fiche côté agent, par date côté équipe).
  const lignes: ReportRow[] = equipe ? (rapportEquipe.data?.par_jour ?? []) : (rapport.data?.lignes ?? []).map(l => ({ ...l, nb_fiches: 1 }))
  const pret = equipe ? !!rapportEquipe.data : !!rapport.data
  const busy = equipe ? rapportEquipe.busy : rapport.busy
  const error = (equipe ? rapportEquipe.error : rapport.error) || ''
  const valeur = (k: Indic, debut: string, fin: string) => somme(lignes, INDICS[k].jour, debut, fin)
  const totaux = equipe ? agregatsEquipe.data?.totaux : agregats.data
  const sousPret = couvertureSousPret(totaux)
  const couverture = sousPret.taux
  // Clients sous prêt non parcourus, cumulés sur les fiches (base − parcourus).
  const nonParcourus = Number.isFinite(sousPret.base) && Number.isFinite(sousPret.parcourus) ? Math.max(0, sousPret.base - sousPret.parcourus) : NaN

  // Rythme attendu = part des jours ouvrés du mois écoulée.
  const rythme = Math.round(joursOuvres(mois.debut, todayLome()) / Math.max(1, joursOuvres(mois.debut, finMois(mois.debut))) * 100)
  const contributionsDe = (k: Indic): Contribution[] => { const d = zonesPar[k].data; return equipe || !d ? [] : (d.lignes.find(l => l.agent_id === agentId)?.contributions ?? d.lignes[0]?.contributions ?? []) }
  const zonesEquipeDe = (k: Indic) => equipe ? (zonesPar[k].data?.lignes ?? []).filter(l => l.zone_id && Number(l.objectif) > 0) : []
  // Objectif du mois par indicateur : zones de l'agent (réalisé de la zone, tous collaborateurs) ou zones de l'équipe.
  const objectif = (k: Indic): IndicObjectif | null => {
    if (!zonesPar[k].data) return null
    const z = equipe ? zonesEquipeDe(k).map(x => ({ o: Number(x.objectif), r: Number(x.realise) }))
      : contributionsDe(k).filter(c => Number(c.objectif_zone) > 0).map(c => ({ o: Number(c.objectif_zone), r: Number(c.realise_zone || 0) }))
    const o = z.reduce((s, x) => s + x.o, 0), r = z.reduce((s, x) => s + x.r, 0)
    return { objectif: o, realise: r, realise_sans_zone: 0, nb_zones_avec_objectif: z.length, taux: o > 0 ? Math.round(r / o * 1000) / 10 : null }
  }

  const evolution = Array.from({ length: 6 }, (_, i) => {
    const d = moisDecale(debut6, i)
    return { mois: d.slice(0, 7), realise: somme(lignes, INDICS[serie].jour, d, finMois(d)), objectif: 0 }
  })
  const contributions = contributionsDe(serie), zonesEquipe = zonesEquipeDe(serie)
  const zonesBusy = zonesPar[serie].busy
  const cle = CLASSE[serie]
  const membres = equipe ? [...(classement.data?.lignes ?? [])].sort((a, b) => Number(b[cle]) - Number(a[cle])) : []
  const maxMembre = Math.max(1, ...membres.map(m => Number(m[cle])))

  const card = isDark ? 'rounded-2xl border border-slate-700 bg-slate-800 p-5 text-slate-100' : 'rounded-2xl border border-slate-200 bg-white p-5 text-slate-900 shadow-sm'
  const sub = isDark ? 'text-slate-400' : 'text-slate-500'
  const titre = equipe ? 'Tableau de bord de mon équipe' : 'Mon tableau de bord commercial'
  const libelle = INDICS[serie].label

  return <section aria-label={titre} className="space-y-4">
    <div className="flex flex-wrap items-end justify-between gap-3">
      <div>
        <h2 className={'text-lg font-bold ' + (isDark ? 'text-white' : 'text-slate-900')}>{titre}</h2>
        <p className={'text-xs ' + sub}>Mois en cours jusqu’à aujourd’hui · fiches validées · FCFA</p>
      </div>
      {chef && equipeId && <div role="group" aria-label="Périmètre" className={'flex rounded-xl border p-1 ' + (isDark ? 'border-slate-700' : 'border-slate-200')}>
        {([['moi', 'Moi'], ['equipe', 'Mon équipe']] as const).map(([id, label]) => <button key={id} type="button" aria-pressed={scope === id} onClick={() => setScope(id)}
          className={'rounded-lg px-3 py-1.5 text-sm font-semibold ' + (scope === id ? 'bg-blue-700 text-white' : isDark ? 'text-slate-300' : 'text-slate-600')}>{label}</button>)}
      </div>}
    </div>

    {error && <p role="alert" className="rounded-xl bg-red-50 p-3 text-sm text-red-800">{error}</p>}
    {busy && !pret && <p role="status" className={'text-sm ' + sub}>Chargement du tableau de bord…</p>}

    {pret && <>
      {/* Chiffres clés : valeur, variation et progression vers l'objectif des zones dans la même carte */}
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        {CARTES.map(([k, Icon, fond]) => { const actuel = valeur(k, mois.debut, mois.fin), avant = valeur(k, prec.debut, prec.fin)
          return <KpiCard key={k} titre={INDICS[k].label} icon={Icon} fond={fond} valeur={formatNumber(actuel)} unite={INDICS[k].unite}
            variation={<Variation dark value={variation(actuel, avant)} empty={avant === 0 ? 'Rien le mois précédent à la même date' : '—'} libelle="vs même période du mois dernier" />}
            objectif={objectif(k)} mois={moisLibelle} rythme={rythme} libelleObjectif={equipe ? 'Zones de l’équipe ·' : 'Mes zones ·'} /> })}
        <article className="flex flex-col rounded-2xl bg-gradient-to-br from-sky-600 to-cyan-900 p-5 text-white shadow-lg shadow-sky-900/20">
          <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-white/75">Couverture sous prêt</p><HandCoins size={18} className="text-white/70" /></div>
          <p className="mt-3 text-3xl font-bold tabular-nums">{couverture === null ? '—' : `${formatNumber(couverture)} %`}</p>
          <div className="mt-3 h-2 rounded-full bg-white/20" aria-hidden="true"><div className="h-2 rounded-full bg-white" style={{ width: `${Math.min(100, couverture ?? 0)}%` }} /></div>
          <p className="mt-2 text-xs text-white/85">{Number.isFinite(sousPret.parcourus) ? <><strong className="tabular-nums">{formatNumber(sousPret.parcourus)}</strong> parcourus</> : '—'}{Number.isFinite(sousPret.base) && <> sur <strong className="tabular-nums">{formatNumber(sousPret.base)}</strong>{sousPret.cumul ? ' clients sous prêt (cumul des fiches)' : ' clients sous prêt'}</>}</p>
          {Number.isFinite(nonParcourus) && <p className="mt-auto pt-3 text-[11px] text-white/80">Non parcourus : <strong className="tabular-nums text-white">{formatNumber(nonParcourus)}</strong> clients sous prêt{sousPret.cumul ? ' (cumul)' : ''}</p>}
        </article>
      </div>

      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className={'text-xs ' + sub}>Graphiques, zones{equipe ? ' et classement' : ''} :</p>
        <IndicToggle value={serie} onChange={setSerie} label="Indicateur affiché" dark={isDark} />
      </div>

      <div className="grid gap-4 xl:grid-cols-3">
        <article className={card + ' xl:col-span-2'}>
          <h3 className="flex items-center gap-2 font-bold"><CalendarDays size={18} className="text-blue-500" />{libelle} jour par jour</h3>
          <DailyBars rows={lignes.filter(l => String(l.date).slice(0, 10) >= mois.debut)} period={mois} champ={INDICS[serie].jour} dark={isDark} unite={INDICS[serie].unite} />
        </article>
        <article className={card}>
          <h3 className="flex items-center gap-2 font-bold"><TrendingUp size={18} className="text-blue-500" />Évolution sur 6 mois</h3>
          <p className={'text-xs ' + sub}>{libelle} par mois (le mois en cours s’arrête à aujourd’hui).</p>
          <EvolutionChart points={evolution} dark={isDark} libelle={serie === 'smart' ? 'du collecté' : serie === 'commission' ? 'des commissions' : 'des comptes ouverts'} unite={INDICS[serie].unite} />
        </article>
      </div>

      <div className={'grid gap-4 ' + (equipe ? 'xl:grid-cols-2' : '')}>
        <article className={card}>
          <h3 className="flex items-center gap-2 font-bold"><Target size={18} className="text-blue-500" />{equipe ? 'Zones de l’équipe' : 'Mes zones ce mois'} · {libelle}</h3>
          <p className={'text-xs ' + sub}>Réalisé de la zone (tous collaborateurs) ÷ objectif de la zone en vigueur. Repère = rythme attendu ({rythme} % du mois ouvré écoulé).</p>
          <ul className="mt-4 space-y-3">
            {(equipe
              ? zonesEquipe.map(z => ({ id: z.zone_id!, nom: `${z.zone_nom} #${z.zone_numero ?? ''}`, taux: z.taux, realise: Number(z.realise), objectif: Number(z.objectif), detail: (z.intervenants || []).slice(0, 3).map(i => `${i.prenom} ${i.nom}`).join(', ') }))
              : contributions.map(c => ({ id: c.zone_id, nom: `${c.zone_nom} #${c.zone_numero ?? ''}`, taux: c.taux_zone, realise: Number(c.realise_zone), objectif: Number(c.objectif_zone), detail: c.part === null ? '' : `Ma part : ${formatNumber(c.part)} % · ${unite(serie, Number(c.realise))}` }))
            ).map(z => { const t = ton(z.taux, rythme); return <li key={z.id}>
              <div className="flex items-baseline justify-between gap-2 text-sm"><span className="font-semibold">{z.nom}</span><span className={'font-bold tabular-nums ' + TONS[t].text}>{z.taux === null ? 'Sans objectif' : `${formatNumber(z.taux)} %`}</span></div>
              <div className={'relative mt-1.5 h-2.5 rounded-full ' + (isDark ? 'bg-slate-700' : 'bg-slate-100')}>
                <div className={'h-full rounded-full ' + TONS[t].bar} style={{ width: `${Math.min(100, Math.max(0, Number(z.taux ?? 0)))}%` }} />
                <span className={'absolute -top-1 h-4 border-l-2 ' + (isDark ? 'border-slate-300' : 'border-slate-700')} style={{ left: `${Math.min(100, rythme)}%` }} title={`Rythme attendu : ${rythme} %`} />
              </div>
              <p className={'mt-1 text-xs ' + sub}>{unite(serie, z.realise)}{z.objectif > 0 && <> sur {unite(serie, z.objectif)}</>}{z.detail && <> · {z.detail}</>}</p>
            </li> })}
            {(equipe ? zonesEquipe.length : contributions.length) === 0 && <li className={'text-sm ' + sub}>{zonesBusy ? 'Chargement…' : equipe ? 'Aucune zone avec objectif pour l’équipe ce mois-ci.' : 'Aucune fiche en zone ce mois-ci.'}</li>}
          </ul>
          <p className={'mt-4 flex flex-wrap gap-x-4 gap-y-1 text-xs ' + sub}>{(['vert', 'bleu', 'orange', 'rouge'] as const).map(k => <span key={k} className="flex items-center gap-1.5"><span className={'h-2.5 w-2.5 rounded-full ' + TONS[k].bar} />{TONS[k].label}</span>)}</p>
        </article>
        {equipe && <article className={card}>
          <h3 className="flex items-center gap-2 font-bold"><Users size={18} className="text-blue-500" />Classement de l’équipe · {libelle}</h3>
          <p className={'text-xs ' + sub}>Fiches validées du mois en cours.</p>
          <ol className="mt-4 space-y-2.5">
            {membres.map((m, i) => <li key={m.agent_id} className="text-sm">
              <div className="flex items-baseline justify-between gap-2"><span><span className={'mr-2 tabular-nums ' + sub}>{i + 1}.</span><span className="font-semibold">{m.prenom} {m.nom}</span>{m.role === 'chef' && <span className={'ml-1 text-xs ' + sub}>· Chef</span>}{!m.actif && <span className={'ml-1 text-xs ' + sub}>· inactif</span>}</span><span className="font-bold tabular-nums">{unite(serie, Number(m[cle]))}</span></div>
              <div className={'mt-1 h-2 rounded-full ' + (isDark ? 'bg-slate-700' : 'bg-slate-100')}><div className={'h-full rounded-full ' + (i === 0 && Number(m[cle]) > 0 ? 'bg-blue-700' : 'bg-blue-400')} style={{ width: `${Number(m[cle]) / maxMembre * 100}%` }} /></div>
            </li>)}
            {membres.length === 0 && <li className={'text-sm ' + sub}>{classement.busy ? 'Chargement…' : classement.error ? 'Classement indisponible.' : 'Aucun membre.'}</li>}
          </ol>
        </article>}
      </div>
    </>}
  </section>
}
