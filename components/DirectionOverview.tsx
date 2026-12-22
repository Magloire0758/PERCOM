'use client'
import { useState, type ReactNode } from 'react'
import { ArrowDownRight, ArrowUpRight, CalendarDays, CircleAlert, ClipboardCheck, Coins, FolderPlus, MapPinOff, Target, TrendingUp, UserX, Wallet, Users } from 'lucide-react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { couvertureSousPret, formatDate, formatNumber, todayLome, type Period, type ReportRow } from '@/lib/agent-reporting'
import { NetworkState } from './NetworkWorkspace'

// Vue d'ensemble de la direction (DG, Admin : réseau ou une agence ; RA : son agence).
// Chiffres de collecte, sous prêt, répartition et classement : rapport_reseau / rapport_agence.
// Objectifs, évolution, file et alertes : tableau_bord_direction.

type ZoneObjectif = { zone_id: string; zone_nom: string; zone_numero: number | null; agence_nom: string | null; objectif: number; realise: number; taux: number | null
  objectif_commission?: number; realise_commission?: number; taux_commission?: number | null
  objectif_comptes?: number; realise_comptes?: number; taux_comptes?: number | null }
// Lot R2 : les trois indicateurs clés de la collecte.
export type Indic = 'smart' | 'commission' | 'comptes'
export const INDICS: Record<Indic, { label: string; unite: string; jour: 'smart' | 'commission' | 'comptes_dat'; synthese: string }> = {
  smart: { label: 'Collecté', unite: 'F', jour: 'smart', synthese: 'total_smart' },
  commission: { label: 'Commissions', unite: 'F', jour: 'commission', synthese: 'total_commission' },
  comptes: { label: 'Nb comptes ouverts', unite: '', jour: 'comptes_dat', synthese: 'total_comptes_dat' },
}
export type IndicObjectif = { objectif: number; realise: number; realise_sans_zone: number; nb_zones_avec_objectif: number; taux: number | null }
type EvolutionAnnee = { mois: string; futur: boolean; smart: number; commission: number; comptes: number; objectif_smart: number; objectif_commission: number; objectif_comptes: number }
type Classe = { agent_id: string; nom: string; prenom: string; role: string; agence_id: string | null; agence_nom: string | null; equipe_id: string | null; equipe_nom: string | null; nb_fiches: number | null; smart: number; commission: number; comptes: number }
type Board = {
  ok: true
  periode: { debut: string; fin: string; reference: string; jours_ouvres: number }
  collecte: { actuel: number; precedent: number; debut_precedent: string; fin_precedent: string; commission_actuel?: number; commission_precedent?: number; comptes_actuel?: number; comptes_precedent?: number }
  objectifs: { mois: string; debut: string; fin: string; reference: string; part_ecoulee: number; objectif: number; realise: number; realise_sans_zone: number; taux: number | null; nb_zones_avec_objectif: number; zones: ZoneObjectif[]; indicateurs?: Record<Indic, IndicObjectif> }
  evolution: { mois: string; realise: number; objectif: number; commission?: number }[]
  evolution_annee?: EvolutionAnnee[]
  classement?: Classe[]
  file: { en_attente: number; a_corriger: number; en_attente_anciennes: number }
  alertes: {
    fiches_anciennes: { nb: number; lignes: { fiche_id: string; date: string; jours: number; collaborateur: string; agence_nom: string | null; zone: string | null }[] }
    regularite: { id: string | null; nom: string; nb_membres: number; taux: number }[]
    zones_sans_fiche: { zone_id: string; zone_nom: string; zone_numero: number; agence_nom: string | null; derniere_fiche: string | null; jours_ouvres: number | null }[]
    zones_en_retard: ZoneObjectif[]
  }
}
type Report = { ok: true; synthese: Record<string, number>; par_agence?: ReportRow[]; par_equipe?: ReportRow[]; par_membre: ReportRow[]; par_jour: ReportRow[] }

const card = 'rounded-2xl border border-slate-200 bg-white p-5 shadow-sm'
const compact = (v: number) => new Intl.NumberFormat('fr-FR', { notation: 'compact', maximumFractionDigits: 1 }).format(v)
const moisCourt = (ym: string) => new Date(ym + '-15T12:00:00').toLocaleDateString('fr-FR', { month: 'short' })
const moisLong = (ym: string) => new Date(ym + '-15T12:00:00').toLocaleDateString('fr-FR', { month: 'long', year: 'numeric' })
const PALETTE = ['#1d4ed8', '#3b82f6', '#60a5fa', '#0ea5e9', '#6366f1', '#94a3b8']

// Code couleur commun : progression rapportée au rythme attendu (part du mois écoulée).
export type Ton = 'vert' | 'bleu' | 'orange' | 'rouge' | 'gris'
export const TONS: Record<Ton, { text: string; bar: string; soft: string; label: string }> = {
  vert: { text: 'text-emerald-700', bar: 'bg-emerald-500', soft: 'bg-emerald-50 text-emerald-800', label: 'Objectif atteint' },
  bleu: { text: 'text-blue-700', bar: 'bg-blue-600', soft: 'bg-blue-50 text-blue-800', label: 'Dans le rythme' },
  orange: { text: 'text-amber-700', bar: 'bg-amber-500', soft: 'bg-amber-50 text-amber-800', label: 'À surveiller' },
  rouge: { text: 'text-red-700', bar: 'bg-red-500', soft: 'bg-red-50 text-red-800', label: 'En retard' },
  gris: { text: 'text-slate-400', bar: 'bg-slate-300', soft: 'bg-slate-100 text-slate-600', label: 'Sans objectif' },
}
export function ton(taux: number | null | undefined, rythme: number): Ton {
  if (taux === null || taux === undefined) return 'gris'
  if (taux >= 100) return 'vert'
  const attendu = Math.max(1, rythme)
  return taux >= attendu ? 'bleu' : taux >= attendu * 0.75 ? 'orange' : 'rouge'
}

export default function DirectionOverview({ mode, agenceId, period, preview, prenom, onQueue, onGoals, onMember }: {
  mode: 'reseau' | 'agence'; agenceId: string | null; period: Period; preview: boolean; prenom?: string
  onQueue?: () => void; onGoals?: () => void; onMember?: (id: string) => void
}) {
  const statuts = preview ? ['validee', 'en_attente', 'a_corriger'] : ['validee']
  const parAgence = mode === 'reseau' && !agenceId
  const report = useTeamRpc<Report>(mode === 'reseau' ? 'rapport_reseau' : 'rapport_agence',
    mode === 'reseau'
      ? { p_agence_id: agenceId, p_equipe_id: null, p_membre_id: null, p_agence_active: null, p_date_debut: period.debut, p_date_fin: period.fin, p_statuts: statuts }
      : { p_agence_id: agenceId, p_date_debut: period.debut, p_date_fin: period.fin, p_statuts: statuts })
  const board = useTeamRpc<Board>('tableau_bord_direction', { p_date_debut: period.debut, p_date_fin: period.fin, p_agence_id: agenceId, p_statuts: statuts })
  const refresh = () => { void report.refresh(); void board.refresh() }

  const r = report.data, b = board.data
  const rythme = b?.objectifs.part_ecoulee ?? 0
  const pct = (a: number, p: number | null) => p && p > 0 ? Math.round((a - p) / p * 1000) / 10 : null
  const opt = (v: number | undefined) => v === undefined ? null : Number(v)

  // Valeurs de la période (rapport) ; variation vs même période du mois précédent (tableau de bord).
  const valeur: Record<Indic, number> = {
    smart: Number(r?.synthese.total_smart ?? b?.collecte.actuel ?? 0),
    commission: Number(r?.synthese.total_commission ?? b?.collecte.commission_actuel ?? 0),
    comptes: Number(r?.synthese.total_comptes_dat ?? b?.collecte.comptes_actuel ?? 0),
  }
  const precedent: Record<Indic, number | null> = {
    smart: b ? Number(b.collecte.precedent) : null,
    commission: b ? opt(b.collecte.commission_precedent) : null,
    comptes: b ? opt(b.collecte.comptes_precedent) : null,
  }
  const variation: Record<Indic, number | null> = {
    smart: b ? pct(Number(b.collecte.actuel), precedent.smart) : null,
    commission: b && b.collecte.commission_actuel !== undefined ? pct(Number(b.collecte.commission_actuel), precedent.commission) : null,
    comptes: b && b.collecte.comptes_actuel !== undefined ? pct(Number(b.collecte.comptes_actuel), precedent.comptes) : null,
  }
  // Objectif du mois de référence par indicateur (repli : collecté seul tant que le serveur n'est pas à jour).
  const objectif = (k: Indic): IndicObjectif | null => {
    if (!b) return null
    if (b.objectifs.indicateurs) return b.objectifs.indicateurs[k]
    return k === 'smart' ? { objectif: b.objectifs.objectif, realise: b.objectifs.realise, realise_sans_zone: b.objectifs.realise_sans_zone, nb_zones_avec_objectif: b.objectifs.nb_zones_avec_objectif, taux: b.objectifs.taux } : null
  }

  const [serie, setSerie] = useState<Indic>('smart')
  const [serieEvo, setSerieEvo] = useState<Indic>('smart')
  const [serieZones, setSerieZones] = useState<Indic>('smart')
  const [serieClassement, setSerieClassement] = useState<Indic>('smart')
  const sousPret = r ? couvertureSousPret(r.synthese) : null

  // Répartition : par agence (réseau) ou par équipe (agence ou agence filtrée).
  const repartition = (() => {
    if (!r) return []
    const rows = parAgence
      ? (r.par_agence || []).map(a => ({ id: String(a.agence_id ?? 'sans'), nom: String(a.agence_nom || 'Sans agence'), valeur: Number(a.total_smart || 0) }))
      : (r.par_equipe || []).map(e => ({ id: String(e.equipe_id ?? 'sans'), nom: String(e.equipe_nom || 'Sans équipe'), valeur: Number(e.total_smart || 0) }))
    const tri = rows.filter(x => x.valeur > 0).sort((a, c) => c.valeur - a.valeur)
    if (tri.length <= 6) return tri
    const autres = tri.slice(5).reduce((s, x) => s + x.valeur, 0)
    return [...tri.slice(0, 5), { id: 'autres', nom: `Autres (${tri.length - 5})`, valeur: autres }]
  })()

  // Évolution : janvier → décembre (serveur R2), sinon 6 mois (collecté / commissions).
  const annee = b?.evolution_annee
  const evolution = annee
    ? annee.map(p => ({ mois: p.mois, realise: p.futur ? null : Number(p[serieEvo]), objectif: Number(p[`objectif_${serieEvo}`] ?? 0) }))
    : (b?.evolution || []).map(p => ({ mois: p.mois, realise: serieEvo === 'comptes' ? null : Number(serieEvo === 'commission' ? p.commission ?? 0 : p.realise), objectif: serieEvo === 'smart' ? Number(p.objectif) : 0 }))

  // Zones : indicateur choisi, du plus en retard au plus avancé.
  const zones = (b?.objectifs.zones || []).map(z => serieZones === 'smart'
    ? { ...z }
    : { ...z, objectif: Number(z[`objectif_${serieZones}`] ?? 0), realise: Number(z[`realise_${serieZones}`] ?? 0), taux: z[`taux_${serieZones}`] ?? null })
    .sort((a, c) => (a.taux ?? Infinity) - (c.taux ?? Infinity))

  // Classement : 10 premiers collaborateurs sur l'indicateur choisi.
  const noms = new Map<string, string>([
    ...(r?.par_agence || []).map(a => [String(a.agence_id), String(a.agence_nom || '')] as [string, string]),
    ...(r?.par_equipe || []).map(e => [String(e.equipe_id), String(e.equipe_nom || '')] as [string, string]),
  ])
  const membres: Classe[] = b?.classement ?? (r?.par_membre || []).map(m => ({
    agent_id: String(m.agent_id), nom: String(m.nom), prenom: String(m.prenom), role: String(m.role),
    agence_id: m.agence_id == null ? null : String(m.agence_id), agence_nom: noms.get(String(m.agence_id)) || null,
    equipe_id: m.equipe_id == null ? null : String(m.equipe_id), equipe_nom: noms.get(String(m.equipe_id)) || null,
    nb_fiches: m.nb_fiches == null ? null : Number(m.nb_fiches), smart: Number(m.total_smart || 0), commission: 0, comptes: 0 }))
  const classement = [...membres].sort((a, c) => Number(c[serieClassement]) - Number(a[serieClassement])).slice(0, 10)
  const meilleur = Number(classement[0]?.[serieClassement] || 0)
  const totalClassement = valeur[serieClassement]
  const classementComplet = !!b?.classement

  const nbAlertes = b ? b.alertes.fiches_anciennes.nb + b.alertes.regularite.length + b.alertes.zones_sans_fiche.length + b.alertes.zones_en_retard.length : 0
  const aTraiter = b ? b.file.en_attente + b.file.a_corriger : 0
  const montant = (k: Indic, v: number) => `${formatNumber(v)}${INDICS[k].unite ? ' ' + INDICS[k].unite : ''}`

  return <section aria-label="Vue d’ensemble" className="space-y-5">
    <div className="flex flex-wrap items-end justify-between gap-3">
      <div>
        <h2 className="text-2xl font-bold tracking-tight">{prenom ? `Bonjour, ${prenom}` : 'Vue d’ensemble'}</h2>
        <p className="mt-1 text-sm text-slate-500">Du {formatDate(period.debut)} au {formatDate(period.fin)} · {mode === 'agence' ? 'votre agence' : agenceId ? 'agence sélectionnée' : 'tout le réseau'}</p>
      </div>
      <div className="flex items-center gap-2">
        <span className={'rounded-full px-3 py-1.5 text-xs font-bold ' + (preview ? 'bg-amber-100 text-amber-900' : 'bg-emerald-50 text-emerald-800')}>{preview ? 'PRÉVISUALISATION · tous statuts' : 'OFFICIEL · fiches validées'}</span>
        <button type="button" onClick={refresh} className="rounded-xl border border-slate-200 bg-white px-3 py-1.5 text-xs font-semibold hover:bg-slate-50">Actualiser</button>
      </div>
    </div>

    <NetworkState busy={report.busy && board.busy} error={board.error || report.error} refresh={refresh} />

    {/* 1. Chiffres clés : valeur, variation et progression vers l'objectif du mois dans la même carte */}
    <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3 2xl:grid-cols-5">
      {([['smart', Wallet, 'from-blue-800 to-blue-950 shadow-blue-900/20'], ['commission', Coins, 'from-violet-700 to-indigo-950 shadow-indigo-900/20'], ['comptes', FolderPlus, 'from-emerald-700 to-teal-950 shadow-emerald-900/20']] as const).map(([k, Icon, fond]) =>
        <KpiCard key={k} titre={INDICS[k].label} icon={Icon} fond={fond} valeur={formatNumber(valeur[k])} unite={INDICS[k].unite}
          variation={<Variation dark value={variation[k]} empty={precedent[k] === 0 ? 'Rien à la même période du mois précédent' : '—'} />}
          objectif={objectif(k)} mois={b ? moisLong(b.objectifs.mois) : ''} rythme={rythme} onGoals={onGoals} />)}

      <article className="rounded-2xl bg-gradient-to-br from-sky-600 to-cyan-900 p-5 text-white shadow-lg shadow-sky-900/20">
        <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-white/75">Couverture sous prêt</p><Users size={18} className="text-white/70" /></div>
        <p className="mt-3 text-3xl font-bold tabular-nums">{sousPret?.taux == null ? '—' : formatNumber(sousPret.taux) + ' %'}</p>
        <div className="mt-3 h-2 rounded-full bg-white/20" aria-hidden="true"><div className="h-2 rounded-full bg-white" style={{ width: `${Math.min(100, sousPret?.taux ?? 0)}%` }} /></div>
        <p className="mt-2 text-xs text-white/85">{sousPret ? <>{formatNumber(sousPret.parcourus)} parcourus sur {formatNumber(sousPret.base)} {sousPret.cumul ? 'clients sous prêt (cumul des fiches)' : 'clients sous prêt'}</> : '—'}</p>
        {sousPret && Number.isFinite(sousPret.base) && Number.isFinite(sousPret.parcourus) && <p className="mt-1 text-[11px] text-white/80">Non parcourus : <strong className="tabular-nums text-white">{formatNumber(Math.max(0, sousPret.base - sousPret.parcourus))}</strong> clients sous prêt{sousPret.cumul ? ' (cumul)' : ''}</p>}
      </article>

      <button type="button" onClick={onQueue} disabled={!onQueue} className="rounded-2xl bg-gradient-to-br from-slate-700 to-slate-900 p-5 text-left text-white shadow-lg shadow-slate-900/20 transition enabled:hover:brightness-110">
        <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-white/75">Fiches à traiter</p><ClipboardCheck size={18} className="text-white/70" /></div>
        <p className="mt-3 text-3xl font-bold tabular-nums">{b ? aTraiter : '—'}</p>
        <p className="mt-3 text-xs text-white/85">{b ? <>{b.file.en_attente} en attente · {b.file.a_corriger} à corriger</> : '—'}</p>
        {b && <p className={'mt-1 text-xs font-semibold ' + (b.file.en_attente_anciennes ? 'text-red-300' : 'text-emerald-300')}>{b.file.en_attente_anciennes ? `${b.file.en_attente_anciennes} en attente depuis plus de 3 jours` : 'Aucune fiche en retard de validation'}</p>}
      </button>
    </div>

    {/* 2. Indicateur jour par jour + répartition */}
    <div className="grid gap-4 xl:grid-cols-3">
      <article className={card + ' xl:col-span-2'}>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex flex-wrap items-center gap-3"><h3 className="flex items-center gap-2 font-bold"><CalendarDays size={18} className="text-blue-700" />{INDICS[serie].label} jour par jour</h3>
            <IndicToggle value={serie} onChange={setSerie} label="Indicateur du graphique journalier" /></div>
          <div className="flex items-center gap-4 text-xs text-slate-500"><span className="flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-sm bg-blue-300" />Jour</span><span className="flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-sm bg-blue-800" />Meilleur jour</span><span className="flex items-center gap-1.5"><span className="w-5 border-t-2 border-dashed border-amber-500" />Moyenne par jour ouvré</span></div>
        </div>
        {r ? <DailyBars rows={r.par_jour} period={period} champ={INDICS[serie].jour} unite={INDICS[serie].unite} /> : <div className="h-56" />}
      </article>
      <article className={card}>
        <h3 className="font-bold">{parAgence ? 'Collecte par agence' : 'Collecte par équipe'}</h3>
        {r ? repartition.length ? <Donut items={repartition} /> : <p className="mt-6 text-sm text-slate-500">Aucune collecte sur la période.</p> : <div className="h-56" />}
      </article>
    </div>

    {/* 3. Évolution sur l'année + alertes */}
    <div className="grid gap-4 xl:grid-cols-3">
      <article className={card + ' xl:col-span-2'}>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex flex-wrap items-center gap-3"><h3 className="flex items-center gap-2 font-bold"><TrendingUp size={18} className="text-blue-700" />Évolution {annee ? `${annee[0]?.mois.slice(0, 4)} · ` : '· '}{INDICS[serieEvo].label.toLowerCase()}</h3>
            <IndicToggle value={serieEvo} onChange={setSerieEvo} label="Indicateur de l’évolution" disabled={annee ? [] : ['comptes']} /></div>
          <div className="flex items-center gap-4 text-xs text-slate-500"><span className="flex items-center gap-1.5"><span className="h-0.5 w-5 bg-blue-600" />Réalisé</span><span className="flex items-center gap-1.5"><span className="w-5 border-t-2 border-dashed border-slate-400" />Objectif des zones</span></div>
        </div>
        {b ? <EvolutionChart points={evolution} libelle={INDICS[serieEvo].label.toLowerCase()} unite={INDICS[serieEvo].unite} /> : <div className="h-56" />}
        <p className="text-xs text-slate-500">{annee ? 'De janvier à décembre ; le mois en cours est arrêté au ' : 'Six mois jusqu’au mois de fin de période ; le dernier mois est arrêté au '}{b ? formatDate(b.objectifs.reference) : '—'}{annee ? ' ; mois à venir : objectif seul.' : '.'}</p>
      </article>
      <Alerts board={b} total={nbAlertes} parAgence={mode === 'reseau' && !agenceId} onQueue={onQueue} />
    </div>

    {/* 4. Objectifs par zone */}
      <article className={card}>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex flex-wrap items-center gap-3"><h3 className="flex items-center gap-2 font-bold"><Target size={18} className="text-blue-700" />Objectifs par zone{b && <span className="text-sm font-normal text-slate-500">· {moisLong(b.objectifs.mois)}</span>}</h3>
            <IndicToggle value={serieZones} onChange={setSerieZones} label="Indicateur des objectifs par zone" /></div>
          {onGoals && <button type="button" onClick={onGoals} className="text-xs font-semibold text-blue-700">Tableau de bord des objectifs →</button>}
        </div>
        {b && <div className="mt-3 flex flex-wrap gap-3 text-[11px] text-slate-500">{(['vert', 'bleu', 'orange', 'rouge'] as Ton[]).map(t => <span key={t} className="flex items-center gap-1.5"><span className={'h-2 w-2 rounded-full ' + TONS[t].bar} />{TONS[t].label}</span>)}<span className="flex items-center gap-1.5"><span className="h-3 w-0.5 bg-slate-700" />Rythme attendu ({rythme} %)</span></div>}
        {b && <ZoneBars zones={zones} rythme={rythme} showAgency={mode === 'reseau' && !agenceId} indic={serieZones} />}
        {b && Number(objectif(serieZones)?.realise_sans_zone ?? 0) > 0 && <p className="mt-3 text-xs text-slate-500">Dont {montant(serieZones, Number(objectif(serieZones)!.realise_sans_zone))} sur des fiches sans zone (comptés dans le total).</p>}
      </article>

    {/* 5. Classement */}
    <article className={card}>
      <div className="flex flex-wrap items-center gap-3">
        <h3 className="font-bold">Meilleurs collaborateurs · {INDICS[serieClassement].label.toLowerCase()}</h3>
        <IndicToggle value={serieClassement} onChange={setSerieClassement} label="Indicateur du classement" disabled={classementComplet ? [] : ['commission', 'comptes']} />
      </div>
      <div className="mt-3 overflow-x-auto">
        <table className="w-full text-left text-sm">
          <thead><tr className="text-xs text-slate-500">
            <th className="border-b px-3 py-2 font-semibold">#</th>
            <th className="border-b px-3 py-2 font-semibold">Collaborateur</th>
            <th className="border-b px-3 py-2 font-semibold">{parAgence ? 'Agence' : 'Équipe'}</th>
            <th className="border-b px-3 py-2 text-right font-semibold">Fiches</th>
            <th className="border-b px-3 py-2 text-right font-semibold">{INDICS[serieClassement].label}</th>
            <th className="border-b px-3 py-2 font-semibold">Part du total</th>
          </tr></thead>
          <tbody>
            {classement.map((m, i) => { const v = Number(m[serieClassement] || 0); const part = totalClassement > 0 ? v / totalClassement * 100 : 0; const id = m.agent_id; return <tr key={id} className="border-b border-slate-100 last:border-0 hover:bg-slate-50">
              <td className="px-3 py-2.5"><span className={'inline-flex h-6 w-6 items-center justify-center rounded-full text-xs font-bold ' + (i < 3 ? 'bg-blue-700 text-white' : 'bg-slate-100 text-slate-600')}>{i + 1}</span></td>
              <td className="px-3 py-2.5">{onMember ? <button type="button" className="font-semibold hover:text-blue-700" onClick={() => onMember(id)}>{m.prenom} {m.nom}</button> : <strong>{m.prenom} {m.nom}</strong>}{m.role === 'chef' && <span className="ml-2 rounded bg-slate-100 px-1.5 py-0.5 text-[10px] font-semibold text-slate-600">Chef</span>}</td>
              <td className="px-3 py-2.5 text-xs text-slate-500">{(parAgence ? m.agence_nom : m.equipe_nom) || (parAgence ? 'Sans agence' : 'Sans équipe')}</td>
              <td className="px-3 py-2.5 text-right tabular-nums">{m.nb_fiches == null ? '—' : formatNumber(m.nb_fiches)}</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{montant(serieClassement, v)}</td>
              <td className="px-3 py-2.5"><span className="flex items-center gap-2"><span className="h-1.5 w-28 rounded-full bg-slate-100"><span className="block h-1.5 rounded-full bg-blue-600" style={{ width: `${meilleur > 0 ? v / meilleur * 100 : 0}%` }} /></span><span className="text-xs tabular-nums text-slate-500">{formatNumber(Math.round(part * 10) / 10)} %</span></span></td>
            </tr> })}
            {r && classement.length === 0 && <tr><td colSpan={6} className="px-3 py-6 text-sm text-slate-500">Aucune fiche sur la période.</td></tr>}
          </tbody>
        </table>
      </div>
    </article>
  </section>
}

export function IndicToggle({ value, onChange, label, disabled = [], dark = false }: { value: Indic; onChange: (v: Indic) => void; label: string; disabled?: Indic[]; dark?: boolean }) {
  return <div role="group" aria-label={label} className={'flex rounded-lg border p-0.5 text-xs ' + (dark ? 'border-slate-700' : 'border-slate-200')}>{(Object.keys(INDICS) as Indic[]).filter(k => !disabled.includes(k)).map(k =>
    <button key={k} type="button" aria-pressed={value === k} onClick={() => onChange(k)} className={'rounded-md px-2.5 py-1 font-semibold ' + (value === k ? 'bg-blue-700 text-white' : dark ? 'text-slate-300 hover:bg-slate-700' : 'text-slate-600 hover:bg-slate-100')}>{INDICS[k].label}</button>)}</div>
}

export function KpiCard({ titre, icon: Icon, fond, valeur, unite, variation, objectif, mois, rythme, onGoals, libelleObjectif }: {
  titre: string; icon: typeof Wallet; fond: string; valeur: string; unite: string; variation: ReactNode
  objectif: IndicObjectif | null; mois: string; rythme: number; onGoals?: () => void; libelleObjectif?: string
}) {
  const t = objectif ? ton(objectif.taux, rythme) : 'gris'
  const unit = unite ? ' ' + unite : ''
  return <article className={'flex flex-col rounded-2xl bg-gradient-to-br p-5 text-white shadow-lg ' + fond}>
    <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-white/75">{titre}</p><Icon size={18} className="text-white/70" /></div>
    <p className="mt-3 text-3xl font-bold tabular-nums">{valeur}{unite && <span className="ml-1 text-sm font-medium text-white/70">{unite}</span>}</p>
    <p className="mt-2 flex flex-wrap items-center gap-1.5 text-xs">{variation}</p>
    <div className="mt-auto pt-4">
      {objectif && objectif.objectif > 0 ? <>
        <div className="flex items-baseline justify-between gap-2 text-xs">
          <span className="text-white/80">{libelleObjectif ?? 'Objectif'} {mois}</span>
          <strong className="text-base tabular-nums">{objectif.taux === null ? '—' : formatNumber(objectif.taux) + ' %'}</strong>
        </div>
        <div className="relative mt-1.5 h-2 rounded-full bg-white/20" role="img" aria-label={`${titre} : ${objectif.taux ?? 0} % de l’objectif de ${mois}, rythme attendu ${rythme} %`}>
          <div className="h-2 rounded-full bg-white" style={{ width: `${Math.min(100, Number(objectif.taux ?? 0))}%` }} />
          <div className="absolute -top-1 h-4 w-0.5 rounded bg-slate-900/70" style={{ left: `${Math.min(100, rythme)}%` }} title={`Rythme attendu : ${rythme} %`} />
        </div>
        <div className="mt-1.5 flex flex-wrap items-center justify-between gap-1 text-[11px] text-white/80">
          <span className="tabular-nums">{compact(Number(objectif.realise))} / {compact(Number(objectif.objectif))}{unit}</span>
          {onGoals ? <button type="button" onClick={onGoals} className={'rounded-full bg-white px-2 py-0.5 font-semibold ' + TONS[t].text}>{TONS[t].label}</button>
            : <span className={'rounded-full bg-white px-2 py-0.5 font-semibold ' + TONS[t].text}>{TONS[t].label}</span>}
        </div>
      </> : <p className="text-[11px] text-white/70">{objectif ? `Aucun objectif de zone pour ${mois}.` : 'Objectif non disponible.'}</p>}
    </div>
  </article>
}

export function EvolutionChart({ points, dark = false, libelle = 'du collecté', unite = 'F' }: { points: { mois: string; realise: number | null; objectif: number }[]; dark?: boolean; libelle?: string; unite?: string }) {
  // realise = null : mois à venir (seul l'objectif est tracé).
  const W = 640, H = 230, L = 52, R = 16, T = 16, B = 30
  const u = unite ? ' ' + unite : ''
  const max = Math.max(1, ...points.flatMap(p => [Number(p.realise ?? 0), Number(p.objectif)])) * 1.1
  const x = (i: number) => L + (points.length <= 1 ? 0 : i * (W - L - R) / (points.length - 1))
  const y = (v: number) => T + (H - T - B) * (1 - v / max)
  const reels = points.map((p, i) => ({ p, i })).filter(({ p }) => p.realise !== null)
  const path = (xs: { i: number; v: number }[]) => xs.map(({ i, v }, k) => `${k ? 'L' : 'M'}${x(i).toFixed(1)},${y(v).toFixed(1)}`).join(' ')
  const ligneReel = path(reels.map(({ p, i }) => ({ i, v: Number(p.realise) })))
  const ligneObjectif = path(points.map((p, i) => ({ i, v: Number(p.objectif) })))
  const area = reels.length ? `${ligneReel} L${x(reels[reels.length - 1].i).toFixed(1)},${y(0)} L${x(reels[0].i).toFixed(1)},${y(0)} Z` : ''
  const ticks = [0, 0.25, 0.5, 0.75, 1].map(f => max / 1.1 * f)
  const hasObjective = points.some(p => Number(p.objectif) > 0)
  return <svg viewBox={`0 0 ${W} ${H}`} className="mt-4 h-56 w-full" role="img" aria-label={`Évolution mensuelle ${libelle} et de l’objectif des zones`}>
    <defs><linearGradient id="evo-fill" x1="0" x2="0" y1="0" y2="1"><stop offset="0%" stopColor="#2563eb" stopOpacity="0.18" /><stop offset="100%" stopColor="#2563eb" stopOpacity="0" /></linearGradient></defs>
    {ticks.map(v => <g key={v}><line x1={L} x2={W - R} y1={y(v)} y2={y(v)} stroke={dark ? '#334155' : '#e2e8f0'} strokeWidth="1" /><text x={L - 8} y={y(v) + 4} textAnchor="end" fontSize="10" fill="#94a3b8">{compact(v)}</text></g>)}
    {area && <path d={area} fill="url(#evo-fill)" />}
    {hasObjective && <path d={ligneObjectif} fill="none" stroke="#94a3b8" strokeWidth="2" strokeDasharray="6 5" />}
    {reels.length > 0 && <path d={ligneReel} fill="none" stroke="#2563eb" strokeWidth="2.5" strokeLinejoin="round" />}
    {points.map((p, i) => { const obj = Number(p.objectif), v = p.realise; const ok = obj > 0 && v !== null && v >= obj; return <g key={p.mois}>
      {v !== null ? <circle cx={x(i)} cy={y(v)} r="4.5" fill="#fff" stroke={ok ? '#10b981' : '#2563eb'} strokeWidth="2.5"><title>{`${moisLong(p.mois)} : ${formatNumber(v)}${u}${obj > 0 ? ` · objectif ${formatNumber(Math.round(obj))}${u} (${Math.round(v / obj * 100)} %)` : ''}`}</title></circle>
        : obj > 0 && <circle cx={x(i)} cy={y(obj)} r="3" fill="#94a3b8"><title>{`${moisLong(p.mois)} : objectif ${formatNumber(Math.round(obj))}${u}`}</title></circle>}
      <text x={x(i)} y={H - 8} textAnchor="middle" fontSize="11" fill={v === null ? '#cbd5e1' : '#64748b'}>{moisCourt(p.mois)}</text>
    </g> })}
  </svg>
}

export function Donut({ items }: { items: { id: string; nom: string; valeur: number }[] }) {
  const total = items.reduce((s, x) => s + x.valeur, 0)
  const R = 54, C = 2 * Math.PI * R
  const arcs = items.map(it => (total > 0 ? it.valeur / total * C : 0))
  const offsets = arcs.map((_, i) => arcs.slice(0, i).reduce((s, v) => s + v, 0))
  return <div className="mt-4 flex flex-col items-center gap-4 sm:flex-row xl:flex-col 2xl:flex-row">
    <svg viewBox="0 0 140 140" className="h-40 w-40 shrink-0" role="img" aria-label="Répartition de la collecte">
      <circle cx="70" cy="70" r={R} fill="none" stroke="#f1f5f9" strokeWidth="18" />
      {items.map((it, i) => <circle key={it.id} cx="70" cy="70" r={R} fill="none" stroke={PALETTE[i % PALETTE.length]} strokeWidth="18" strokeDasharray={`${arcs[i]} ${C - arcs[i]}`} strokeDashoffset={-offsets[i]} transform="rotate(-90 70 70)"><title>{`${it.nom} : ${formatNumber(it.valeur)} F`}</title></circle>)}
      <text x="70" y="66" textAnchor="middle" fontSize="10" fill="#64748b">Total</text>
      <text x="70" y="82" textAnchor="middle" fontSize="14" fontWeight="700" fill="#0f172a">{compact(total)}</text>
    </svg>
    <ul className="w-full space-y-2 text-xs">{items.map((it, i) => <li key={it.id} className="flex items-center justify-between gap-2">
      <span className="flex min-w-0 items-center gap-2"><span className="h-2.5 w-2.5 shrink-0 rounded-sm" style={{ backgroundColor: PALETTE[i % PALETTE.length] }} /><span className="truncate">{it.nom}</span></span>
      <span className="shrink-0 font-semibold tabular-nums">{total > 0 ? Math.round(it.valeur / total * 100) : 0} %</span>
    </li>)}</ul>
  </div>
}

function ZoneBars({ zones, rythme, showAgency, indic = 'smart' }: { zones: ZoneObjectif[]; rythme: number; showAgency: boolean; indic?: Indic }) {
  const avec = zones.filter(z => Number(z.objectif) > 0)
  const sans = zones.filter(z => !(Number(z.objectif) > 0) && Number(z.realise) > 0).length
  const u = INDICS[indic].unite ? ' ' + INDICS[indic].unite : ''
  if (!avec.length && !sans) return <p className="mt-6 text-sm text-slate-500">Aucune zone avec objectif ou réalisation ({INDICS[indic].label.toLowerCase()}) ce mois-ci.</p>
  return <>
    <ul className="mt-4 grid max-h-96 gap-x-8 gap-y-3 overflow-y-auto pr-1 lg:grid-cols-2">{avec.map(z => { const t = ton(z.taux, rythme); return <li key={z.zone_id}>
      <div className="flex items-baseline justify-between gap-3 text-sm">
        <span className="min-w-0 truncate"><strong>Zone {z.zone_numero} · {z.zone_nom}</strong>{showAgency && z.agence_nom && <span className="ml-2 text-xs text-slate-400">{z.agence_nom}</span>}</span>
        <span className="shrink-0 text-xs tabular-nums text-slate-500">{compact(Number(z.realise))} / {compact(Number(z.objectif))}{u} · <strong className={TONS[t].text}>{z.taux === null ? '—' : formatNumber(z.taux) + ' %'}</strong></span>
      </div>
      <div className="relative mt-1.5 h-2 rounded-full bg-slate-100" aria-hidden="true">
        <div className={'h-2 rounded-full ' + TONS[t].bar} style={{ width: `${Math.min(100, Number(z.taux ?? 0))}%` }} />
        <div className="absolute -top-0.5 h-3 w-0.5 bg-slate-700/70" style={{ left: `${Math.min(100, rythme)}%` }} />
      </div>
    </li> })}</ul>
    {sans > 0 && <p className="mt-3 text-xs text-amber-700">{sans} zone(s) avec une réalisation mais sans objectif ({INDICS[indic].label.toLowerCase()}) ce mois-ci.</p>}
  </>
}

function Alerts({ board, total, parAgence, onQueue }: { board: Board | null; total: number; parAgence: boolean; onQueue?: () => void }) {
  if (!board) return <article className={card}><h3 className="font-bold">Alertes</h3></article>
  const a = board.alertes
  const groupes = [
    { cle: 'fiches', icon: ClipboardCheck, ton: 'rouge' as Ton, titre: 'Fiches en attente depuis plus de 3 jours', nb: a.fiches_anciennes.nb,
      lignes: a.fiches_anciennes.lignes.map(l => `${l.collaborateur} · ${formatDate(l.date)} (${l.jours} j)${parAgence && l.agence_nom ? ' · ' + l.agence_nom : ''}`), action: onQueue },
    { cle: 'retard', icon: Target, ton: 'rouge' as Ton, titre: 'Zones sous 50 % de l’objectif (après la mi-mois)', nb: a.zones_en_retard.length,
      lignes: a.zones_en_retard.map(z => `Zone ${z.zone_numero} · ${z.zone_nom} — ${formatNumber(Number(z.taux))} %${parAgence && z.agence_nom ? ' · ' + z.agence_nom : ''}`) },
    { cle: 'sansfiche', icon: MapPinOff, ton: 'orange' as Ton, titre: 'Zones sans fiche depuis 5 jours ouvrés', nb: a.zones_sans_fiche.length,
      lignes: a.zones_sans_fiche.map(z => `Zone ${z.zone_numero} · ${z.zone_nom} — ${z.derniere_fiche ? `dernière fiche le ${formatDate(z.derniere_fiche)}` : 'aucune fiche'}${parAgence && z.agence_nom ? ' · ' + z.agence_nom : ''}`) },
    { cle: 'regularite', icon: UserX, ton: 'orange' as Ton, titre: parAgence ? 'Agences sous 70 % de régularité de saisie' : 'Collaborateurs sous 70 % de régularité de saisie', nb: a.regularite.length,
      lignes: a.regularite.map(x => `${x.nom} — ${formatNumber(Number(x.taux))} %${parAgence ? ` (${x.nb_membres} collab.)` : ''}`) },
  ]
  return <article className={card}>
    <div className="flex items-center justify-between"><h3 className="flex items-center gap-2 font-bold"><CircleAlert size={18} className={total ? 'text-red-600' : 'text-emerald-600'} />Alertes</h3><span className={'rounded-full px-2.5 py-0.5 text-xs font-bold ' + (total ? 'bg-red-50 text-red-700' : 'bg-emerald-50 text-emerald-700')}>{total}</span></div>
    {total === 0 && <p className="mt-4 rounded-xl bg-emerald-50 p-3 text-sm text-emerald-800">Aucune alerte sur ce périmètre.</p>}
    <ul className="mt-4 space-y-3">{groupes.filter(g => g.nb > 0).map(g => { const Icon = g.icon; return <li key={g.cle} className="rounded-xl border border-slate-100 p-3">
      <div className="flex items-start justify-between gap-2">
        <p className="flex items-start gap-2 text-sm font-semibold"><span className={'mt-0.5 rounded-lg p-1 ' + TONS[g.ton].soft}><Icon size={14} /></span>{g.titre}</p>
        <span className={'shrink-0 rounded-full px-2 py-0.5 text-xs font-bold ' + TONS[g.ton].soft}>{g.nb}</span>
      </div>
      <ul className="mt-2 space-y-1 pl-8 text-xs text-slate-600">{g.lignes.slice(0, 4).map(l => <li key={l} className="truncate" title={l}>{l}</li>)}{g.nb > 4 && <li className="text-slate-400">et {g.nb - Math.min(4, g.lignes.length)} autre(s)…</li>}</ul>
      {g.action && <button type="button" onClick={g.action} className="mt-2 pl-8 text-xs font-semibold text-blue-700">Traiter les fiches →</button>}
    </li> })}</ul>
    <p className="mt-3 text-[11px] text-slate-400">Régularité : jours ouvrés (lundi–vendredi) avec au moins une fiche, sur la période jusqu’au {formatDate(board.periode.reference)}.</p>
  </article>
}

export function Gauge({ taux, rythme, tonCle }: { taux: number | null; rythme: number; tonCle: Ton }) {
  // Demi-cercle de 0 à 100 % (au-delà : arc plein) ; repère = rythme attendu.
  const COULEURS: Record<Ton, string> = { vert: '#10b981', bleu: '#2563eb', orange: '#f59e0b', rouge: '#ef4444', gris: '#cbd5e1' }
  const R = 70, CX = 90, CY = 86, L = Math.PI * R
  const part = Math.max(0, Math.min(1, Number(taux ?? 0) / 100))
  const angle = Math.PI * (1 - Math.max(0, Math.min(100, rythme)) / 100)
  const arc = `M${CX - R},${CY} A${R},${R} 0 0 1 ${CX + R},${CY}`
  return <svg viewBox="0 0 180 104" className="mx-auto mt-2 h-28 w-full max-w-[220px]" role="img" aria-label={`Atteinte des objectifs : ${taux === null ? 'sans objectif' : formatNumber(taux) + ' %'}, rythme attendu ${rythme} %`}>
    <path d={arc} fill="none" stroke="#f1f5f9" strokeWidth="16" strokeLinecap="round" />
    {taux !== null && <path d={arc} fill="none" stroke={COULEURS[tonCle]} strokeWidth="16" strokeLinecap="round" strokeDasharray={`${part * L} ${L}`} />}
    <line x1={CX + Math.cos(angle) * (R - 12)} y1={CY - Math.sin(angle) * (R - 12)} x2={CX + Math.cos(angle) * (R + 12)} y2={CY - Math.sin(angle) * (R + 12)} stroke="#334155" strokeWidth="2.5" strokeLinecap="round"><title>{`Rythme attendu : ${rythme} %`}</title></line>
    <text x={CX} y={CY - 10} textAnchor="middle" fontSize="26" fontWeight="700" fill={COULEURS[tonCle] === '#cbd5e1' ? '#94a3b8' : COULEURS[tonCle]}>{taux === null ? '—' : `${formatNumber(Math.round(taux))} %`}</text>
    <text x={CX - R} y={CY + 16} textAnchor="middle" fontSize="9" fill="#94a3b8">0</text>
    <text x={CX + R} y={CY + 16} textAnchor="middle" fontSize="9" fill="#94a3b8">100 %</text>
  </svg>
}

export function DailyBars({ rows, period, champ = 'smart', dark = false, unite = 'F' }: { rows: ReportRow[]; period: Period; champ?: 'smart' | 'commission' | 'comptes_dat'; dark?: boolean; unite?: string }) {
  const u = unite ? ' ' + unite : ''
  // Tous les jours de la période jusqu'à aujourd'hui ; au-delà de 62 jours, regroupement par semaine.
  const fin = period.fin < todayLome() ? period.fin : todayLome()
  const parDate = new Map<string, { smart: number; fiches: number }>()
  for (const r of rows) { const d = String(r.date).slice(0, 10); const cur = parDate.get(d) || { smart: 0, fiches: 0 }; parDate.set(d, { smart: cur.smart + Number(r[champ] || 0), fiches: cur.fiches + Number(r.nb_fiches || 0) }) }
  const jours: { date: string; smart: number; fiches: number; weekend: boolean }[] = []
  for (let d = new Date(period.debut + 'T12:00:00Z'); d.toISOString().slice(0, 10) <= fin && jours.length < 400; d.setUTCDate(d.getUTCDate() + 1)) {
    const iso = d.toISOString().slice(0, 10), v = parDate.get(iso) || { smart: 0, fiches: 0 }
    jours.push({ date: iso, ...v, weekend: d.getUTCDay() === 0 || d.getUTCDay() === 6 })
  }
  if (!jours.length) return <p className="mt-6 text-sm text-slate-500">La période n’a pas encore commencé.</p>
  const hebdo = jours.length > 62
  const barres = hebdo
    ? Object.values(jours.reduce<Record<string, { label: string; date: string; smart: number; fiches: number; weekend: boolean }>>((acc, j) => {
        const d = new Date(j.date + 'T12:00:00Z'); d.setUTCDate(d.getUTCDate() - ((d.getUTCDay() + 6) % 7)); const k = d.toISOString().slice(0, 10)
        acc[k] ||= { label: k, date: k, smart: 0, fiches: 0, weekend: false }; acc[k].smart += j.smart; acc[k].fiches += j.fiches; return acc
      }, {}))
    : jours.map(j => ({ label: j.date, ...j }))
  const ouvres = jours.filter(j => !j.weekend)
  const moyenne = hebdo ? barres.reduce((s, x) => s + x.smart, 0) / barres.length : ouvres.length ? ouvres.reduce((s, j) => s + j.smart, 0) / ouvres.length : 0
  const max = Math.max(1, ...barres.map(x => x.smart), moyenne) * 1.1
  const meilleur = barres.reduce((m, x) => x.smart > m.smart ? x : m, barres[0])
  const W = 640, H = 230, L = 52, R = 10, T = 14, B = 30
  const slot = (W - L - R) / barres.length, bw = Math.max(2, Math.min(28, slot * 0.68))
  const y = (v: number) => T + (H - T - B) * (1 - v / max)
  const pas = Math.ceil(barres.length / 12)
  const lib = (iso: string) => new Date(iso + 'T12:00:00Z').toLocaleDateString('fr-FR', { day: 'numeric', month: hebdo || barres.length > 20 ? 'short' : undefined, timeZone: 'UTC' })
  return <>
    <svg viewBox={`0 0 ${W} ${H}`} className="mt-4 h-56 w-full" role="img" aria-label={(champ === 'commission' ? 'Commissions' : champ === 'comptes_dat' ? 'Comptes ouverts' : 'Collecté') + (hebdo ? ' par semaine' : ' par jour')}>
      {[0, 0.5, 1].map(f => { const v = max / 1.1 * f; return <g key={f}><line x1={L} x2={W - R} y1={y(v)} y2={y(v)} stroke={dark ? '#334155' : '#e2e8f0'} /><text x={L - 8} y={y(v) + 4} textAnchor="end" fontSize="10" fill="#94a3b8">{compact(v)}</text></g> })}
      {barres.map((x, i) => { const cx = L + slot * i + slot / 2, h = Math.max(x.smart > 0 ? 2 : 0, y(0) - y(x.smart)); return <g key={x.date}>
        {x.weekend && !hebdo && <rect x={L + slot * i} y={T} width={slot} height={H - T - B} fill={dark ? '#0f172a' : '#f8fafc'} />}
        <rect x={cx - bw / 2} y={y(0) - h} width={bw} height={h} rx={Math.min(4, bw / 3)} fill={x === meilleur && x.smart > 0 ? (dark ? '#60a5fa' : '#1e40af') : x.weekend ? (dark ? '#475569' : '#cbd5e1') : (dark ? '#1d4ed8' : '#93c5fd')}>
          <title>{`${hebdo ? 'Semaine du ' : ''}${formatDate(x.date)} : ${formatNumber(x.smart)}${u} · ${x.fiches} fiche(s)`}</title>
        </rect>
        {i % pas === 0 && <text x={cx} y={H - 10} textAnchor="middle" fontSize="10" fill="#64748b">{lib(x.date)}</text>}
      </g> })}
      {moyenne > 0 && <line x1={L} x2={W - R} y1={y(moyenne)} y2={y(moyenne)} stroke="#f59e0b" strokeWidth="1.5" strokeDasharray="5 4"><title>{`Moyenne : ${formatNumber(Math.round(moyenne * 10) / 10)}${u}`}</title></line>}
    </svg>
    <p className={'text-xs ' + (dark ? 'text-slate-400' : 'text-slate-500')}>{hebdo ? 'Période longue : barres par semaine.' : 'Week-ends grisés.'} Moyenne {hebdo ? 'par semaine' : 'par jour ouvré'} : <strong>{formatNumber(Math.round(moyenne * 10) / 10)}{u}</strong>{meilleur && meilleur.smart > 0 && <> · meilleur {hebdo ? 'semaine du' : 'jour :'} {formatDate(meilleur.date)} ({formatNumber(meilleur.smart)}{u})</>}.</p>
  </>
}

export function Variation({ value, empty, dark = false, libelle = 'vs même période du mois précédent' }: { value: number | null; empty: string; dark?: boolean; libelle?: string }) {
  if (value === null) return <span className={dark ? 'text-white/70' : 'text-slate-400'}>{empty}</span>
  const up = value >= 0
  const pill = dark ? (up ? 'bg-emerald-400/25 text-white' : 'bg-red-500/40 text-white') : (up ? 'bg-emerald-50 text-emerald-700' : 'bg-red-50 text-red-700')
  return <><span className={'inline-flex items-center gap-0.5 rounded-full px-2 py-0.5 font-bold ' + pill}>{up ? <ArrowUpRight size={13} /> : <ArrowDownRight size={13} />}{up ? '+' : ''}{formatNumber(value)} %</span><span className={dark ? 'text-white/75' : 'text-slate-500'}>{libelle}</span></>
}
