'use client'
import { useState } from 'react'
import { ArrowDownRight, ArrowUpRight, CalendarDays, CircleAlert, ClipboardCheck, Coins, MapPinOff, Target, TrendingUp, UserX, Wallet, Users } from 'lucide-react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatDate, formatNumber, tauxCouvertureSousPret, todayLome, type Period, type ReportRow } from '@/lib/agent-reporting'
import { NetworkState } from './NetworkWorkspace'

// Vue d'ensemble de la direction (DG, Admin : réseau ou une agence ; RA : son agence).
// Chiffres de collecte, sous prêt, répartition et classement : rapport_reseau / rapport_agence.
// Objectifs, évolution, file et alertes : tableau_bord_direction.

type ZoneObjectif = { zone_id: string; zone_nom: string; zone_numero: number | null; agence_nom: string | null; objectif: number; realise: number; taux: number | null }
type Board = {
  ok: true
  periode: { debut: string; fin: string; reference: string; jours_ouvres: number }
  collecte: { actuel: number; precedent: number; debut_precedent: string; fin_precedent: string; commission_actuel?: number; commission_precedent?: number }
  objectifs: { mois: string; debut: string; fin: string; reference: string; part_ecoulee: number; objectif: number; realise: number; realise_sans_zone: number; taux: number | null; nb_zones_avec_objectif: number; zones: ZoneObjectif[] }
  evolution: { mois: string; realise: number; objectif: number; commission?: number }[]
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
  const smart = Number(r?.synthese.total_smart ?? b?.collecte.actuel ?? 0)
  const precedent = b ? Number(b.collecte.precedent) : null
  const variation = precedent && precedent > 0 ? Math.round((Number(b!.collecte.actuel) - precedent) / precedent * 1000) / 10 : null
  const commission = Number(r?.synthese.total_commission ?? b?.collecte.commission_actuel ?? 0)
  const commissionPrec = b && b.collecte.commission_precedent !== undefined ? Number(b.collecte.commission_precedent) : null
  const variationCommission = commissionPrec && commissionPrec > 0 ? Math.round((Number(b!.collecte.commission_actuel ?? 0) - commissionPrec) / commissionPrec * 1000) / 10 : null
  const [serie, setSerie] = useState<'smart' | 'commission'>('smart')
  const couverture = r ? tauxCouvertureSousPret(r.synthese) : null
  const rythme = b?.objectifs.part_ecoulee ?? 0
  const tonGlobal = ton(b?.objectifs.taux, rythme)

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

  // Classement : 10 premiers collaborateurs par collecté.
  const noms = new Map<string, string>([
    ...(r?.par_agence || []).map(a => [String(a.agence_id), String(a.agence_nom || '')] as [string, string]),
    ...(r?.par_equipe || []).map(e => [String(e.equipe_id), String(e.equipe_nom || '')] as [string, string]),
  ])
  const classement = [...(r?.par_membre || [])].sort((a, c) => Number(c.total_smart || 0) - Number(a.total_smart || 0)).slice(0, 10)
  const meilleur = Number(classement[0]?.total_smart || 0)

  const nbAlertes = b ? b.alertes.fiches_anciennes.nb + b.alertes.regularite.length + b.alertes.zones_sans_fiche.length + b.alertes.zones_en_retard.length : 0
  const aTraiter = b ? b.file.en_attente + b.file.a_corriger : 0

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

    {/* 1. Chiffres clés */}
    <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-3 2xl:grid-cols-5">
      <article className="relative overflow-hidden rounded-2xl bg-gradient-to-br from-blue-800 to-blue-950 p-5 text-white shadow-lg shadow-blue-900/20">
        <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-blue-200">Collecté</p><Wallet size={18} className="text-blue-300" /></div>
        <p className="mt-3 text-3xl font-bold tabular-nums">{formatNumber(smart)}<span className="ml-1 text-sm font-medium text-blue-200">F</span></p>
        <p className="mt-3 flex items-center gap-1.5 text-xs">
          {variation === null ? <span className="text-blue-200">{precedent === 0 ? 'Aucune collecte le mois précédent' : '—'}</span>
            : <><span className={'inline-flex items-center gap-0.5 rounded-full px-2 py-0.5 font-bold ' + (variation >= 0 ? 'bg-emerald-400/20 text-emerald-200' : 'bg-red-400/20 text-red-200')}>{variation >= 0 ? <ArrowUpRight size={13} /> : <ArrowDownRight size={13} />}{variation >= 0 ? '+' : ''}{formatNumber(variation)} %</span><span className="text-blue-200">vs même période du mois précédent</span></>}
        </p>
      </article>

      <article className={card}>
        <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-slate-500">Commissions</p><Coins size={18} className="text-slate-400" /></div>
        <p className="mt-3 text-3xl font-bold tabular-nums">{formatNumber(commission)}<span className="ml-1 text-sm font-medium text-slate-400">F</span></p>
        <p className="mt-3 flex items-center gap-1.5 text-xs">
          <Variation value={variationCommission} empty={commissionPrec === 0 ? 'Aucune commission le mois précédent' : '—'} />
        </p>
      </article>

      <button type="button" onClick={onGoals} disabled={!onGoals} className={card + ' text-left transition enabled:hover:border-blue-400'}>
        <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-slate-500">Atteinte des objectifs</p><Target size={18} className="text-slate-400" /></div>
        {b ? <Gauge taux={b.objectifs.taux} rythme={rythme} tonCle={tonGlobal} /> : <div className="h-28" />}
        <p className="mt-1 text-center text-xs text-slate-500">{b ? <>{moisLong(b.objectifs.mois)} · <span className={'font-semibold ' + TONS[tonGlobal].text}>{TONS[tonGlobal].label}</span></> : '—'}</p>
        {b && <p className="mt-0.5 text-center text-[11px] text-slate-400">{compact(Number(b.objectifs.realise))} / {compact(Number(b.objectifs.objectif))} F · rythme attendu {rythme} %</p>}
      </button>

      <article className={card}>
        <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-slate-500">Couverture sous prêt</p><Users size={18} className="text-slate-400" /></div>
        <p className="mt-3 text-3xl font-bold tabular-nums">{couverture === null ? '—' : formatNumber(couverture) + ' %'}</p>
        <div className="mt-3 h-2 rounded-full bg-slate-100" aria-hidden="true"><div className="h-2 rounded-full bg-sky-500" style={{ width: `${Math.min(100, couverture ?? 0)}%` }} /></div>
        <p className="mt-2 text-xs text-slate-500">{r ? `${formatNumber(Number(r.synthese.total_sous_pret_parcourus ?? 0))} parcourus sur ${formatNumber(Number(r.synthese.total_clients_sous_pret ?? 0))} clients sous prêt` : '—'}</p>
      </article>

      <button type="button" onClick={onQueue} disabled={!onQueue} className={card + ' text-left transition enabled:hover:border-blue-400'}>
        <div className="flex items-center justify-between"><p className="text-xs font-semibold uppercase tracking-wider text-slate-500">Fiches à traiter</p><ClipboardCheck size={18} className="text-slate-400" /></div>
        <p className="mt-3 text-3xl font-bold tabular-nums">{b ? aTraiter : '—'}</p>
        <p className="mt-3 text-xs text-slate-500">{b ? <>{b.file.en_attente} en attente · {b.file.a_corriger} à corriger</> : '—'}</p>
        {b && <p className={'mt-1 text-xs font-semibold ' + (b.file.en_attente_anciennes ? 'text-red-700' : 'text-emerald-700')}>{b.file.en_attente_anciennes ? `${b.file.en_attente_anciennes} en attente depuis plus de 3 jours` : 'Aucune fiche en retard de validation'}</p>}
      </button>
    </div>

    {/* 2. Collecte journalière + répartition */}
    <div className="grid gap-4 xl:grid-cols-3">
      <article className={card + ' xl:col-span-2'}>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div className="flex flex-wrap items-center gap-3"><h3 className="flex items-center gap-2 font-bold"><CalendarDays size={18} className="text-blue-700" />{serie === 'smart' ? 'Collecté' : 'Commissions'} jour par jour</h3>
            <div role="group" aria-label="Série affichée" className="flex rounded-lg border border-slate-200 p-0.5 text-xs">{([['smart', 'Collecté'], ['commission', 'Commissions']] as const).map(([id, label]) => <button key={id} type="button" aria-pressed={serie === id} onClick={() => setSerie(id)} className={'rounded-md px-2.5 py-1 font-semibold ' + (serie === id ? 'bg-blue-700 text-white' : 'text-slate-600 hover:bg-slate-100')}>{label}</button>)}</div></div>
          <div className="flex items-center gap-4 text-xs text-slate-500"><span className="flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-sm bg-blue-300" />Jour</span><span className="flex items-center gap-1.5"><span className="h-2.5 w-2.5 rounded-sm bg-blue-800" />Meilleur jour</span><span className="flex items-center gap-1.5"><span className="w-5 border-t-2 border-dashed border-amber-500" />Moyenne par jour ouvré</span></div>
        </div>
        {r ? <DailyBars rows={r.par_jour} period={period} champ={serie} /> : <div className="h-56" />}
      </article>
      <article className={card}>
        <h3 className="font-bold">{parAgence ? 'Collecte par agence' : 'Collecte par équipe'}</h3>
        {r ? repartition.length ? <Donut items={repartition} /> : <p className="mt-6 text-sm text-slate-500">Aucune collecte sur la période.</p> : <div className="h-56" />}
      </article>
    </div>

    {/* 3. Évolution + alertes */}
    <div className="grid gap-4 xl:grid-cols-3">
      <article className={card + ' xl:col-span-2'}>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h3 className="flex items-center gap-2 font-bold"><TrendingUp size={18} className="text-blue-700" />Évolution du collecté</h3>
          <div className="flex items-center gap-4 text-xs text-slate-500"><span className="flex items-center gap-1.5"><span className="h-0.5 w-5 bg-blue-600" />Réalisé</span><span className="flex items-center gap-1.5"><span className="w-5 border-t-2 border-dashed border-slate-400" />Objectif des zones</span></div>
        </div>
        {b ? <EvolutionChart points={b.evolution} /> : <div className="h-56" />}
        <p className="text-xs text-slate-500">Six mois jusqu’au mois de fin de période ; le dernier mois est arrêté au {b ? formatDate(b.objectifs.reference) : '—'}.</p>
      </article>
      <Alerts board={b} total={nbAlertes} parAgence={mode === 'reseau' && !agenceId} onQueue={onQueue} />
    </div>

    {/* 4. Objectifs par zone */}
      <article className={card}>
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h3 className="flex items-center gap-2 font-bold"><Target size={18} className="text-blue-700" />Objectifs par zone{b && <span className="text-sm font-normal text-slate-500">· {moisLong(b.objectifs.mois)}</span>}</h3>
          {onGoals && <button type="button" onClick={onGoals} className="text-xs font-semibold text-blue-700">Tableau de bord des objectifs →</button>}
        </div>
        {b && <div className="mt-3 flex flex-wrap gap-3 text-[11px] text-slate-500">{(['vert', 'bleu', 'orange', 'rouge'] as Ton[]).map(t => <span key={t} className="flex items-center gap-1.5"><span className={'h-2 w-2 rounded-full ' + TONS[t].bar} />{TONS[t].label}</span>)}<span className="flex items-center gap-1.5"><span className="h-3 w-0.5 bg-slate-700" />Rythme attendu ({rythme} %)</span></div>}
        {b && <ZoneBars zones={b.objectifs.zones} rythme={rythme} showAgency={mode === 'reseau' && !agenceId} />}
        {b && b.objectifs.realise_sans_zone > 0 && <p className="mt-3 text-xs text-slate-500">Dont {formatNumber(b.objectifs.realise_sans_zone)} F collectés sur des fiches sans zone (comptés dans le total).</p>}
      </article>

    {/* 5. Classement */}
    <article className={card}>
      <h3 className="font-bold">Meilleurs collaborateurs · collecté</h3>
      <div className="mt-3 overflow-x-auto">
        <table className="w-full text-left text-sm">
          <thead><tr className="text-xs text-slate-500">
            <th className="border-b px-3 py-2 font-semibold">#</th>
            <th className="border-b px-3 py-2 font-semibold">Collaborateur</th>
            <th className="border-b px-3 py-2 font-semibold">{mode === 'reseau' && !agenceId ? 'Agence' : 'Équipe'}</th>
            <th className="border-b px-3 py-2 text-right font-semibold">Fiches</th>
            <th className="border-b px-3 py-2 text-right font-semibold">Collecté</th>
            <th className="border-b px-3 py-2 font-semibold">Part de la collecte</th>
          </tr></thead>
          <tbody>
            {classement.map((m, i) => { const v = Number(m.total_smart || 0); const part = smart > 0 ? v / smart * 100 : 0; const id = String(m.agent_id); return <tr key={id} className="border-b border-slate-100 last:border-0 hover:bg-slate-50">
              <td className="px-3 py-2.5"><span className={'inline-flex h-6 w-6 items-center justify-center rounded-full text-xs font-bold ' + (i < 3 ? 'bg-blue-700 text-white' : 'bg-slate-100 text-slate-600')}>{i + 1}</span></td>
              <td className="px-3 py-2.5">{onMember ? <button type="button" className="font-semibold hover:text-blue-700" onClick={() => onMember(id)}>{String(m.prenom)} {String(m.nom)}</button> : <strong>{String(m.prenom)} {String(m.nom)}</strong>}{m.role === 'chef' && <span className="ml-2 rounded bg-slate-100 px-1.5 py-0.5 text-[10px] font-semibold text-slate-600">Chef</span>}</td>
              <td className="px-3 py-2.5 text-xs text-slate-500">{noms.get(String(mode === 'reseau' && !agenceId ? m.agence_id : m.equipe_id)) || (mode === 'reseau' && !agenceId ? 'Sans agence' : 'Sans équipe')}</td>
              <td className="px-3 py-2.5 text-right tabular-nums">{formatNumber(Number(m.nb_fiches || 0))}</td>
              <td className="px-3 py-2.5 text-right font-semibold tabular-nums">{formatNumber(v)} F</td>
              <td className="px-3 py-2.5"><span className="flex items-center gap-2"><span className="h-1.5 w-28 rounded-full bg-slate-100"><span className="block h-1.5 rounded-full bg-blue-600" style={{ width: `${meilleur > 0 ? v / meilleur * 100 : 0}%` }} /></span><span className="text-xs tabular-nums text-slate-500">{formatNumber(Math.round(part * 10) / 10)} %</span></span></td>
            </tr> })}
            {r && classement.length === 0 && <tr><td colSpan={6} className="px-3 py-6 text-sm text-slate-500">Aucune fiche sur la période.</td></tr>}
          </tbody>
        </table>
      </div>
    </article>
  </section>
}

export function EvolutionChart({ points, dark = false, libelle = 'du collecté' }: { points: Board['evolution']; dark?: boolean; libelle?: string }) {
  const W = 640, H = 230, L = 52, R = 16, T = 16, B = 30
  const max = Math.max(1, ...points.flatMap(p => [Number(p.realise), Number(p.objectif)])) * 1.1
  const x = (i: number) => L + (points.length <= 1 ? 0 : i * (W - L - R) / (points.length - 1))
  const y = (v: number) => T + (H - T - B) * (1 - v / max)
  const line = (key: 'realise' | 'objectif') => points.map((p, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(Number(p[key])).toFixed(1)}`).join(' ')
  const area = `${line('realise')} L${x(points.length - 1).toFixed(1)},${y(0)} L${x(0).toFixed(1)},${y(0)} Z`
  const ticks = [0, 0.25, 0.5, 0.75, 1].map(f => max / 1.1 * f)
  const hasObjective = points.some(p => Number(p.objectif) > 0)
  return <svg viewBox={`0 0 ${W} ${H}`} className="mt-4 h-56 w-full" role="img" aria-label={`Évolution mensuelle ${libelle} et de l’objectif des zones`}>
    <defs><linearGradient id="evo-fill" x1="0" x2="0" y1="0" y2="1"><stop offset="0%" stopColor="#2563eb" stopOpacity="0.18" /><stop offset="100%" stopColor="#2563eb" stopOpacity="0" /></linearGradient></defs>
    {ticks.map(v => <g key={v}><line x1={L} x2={W - R} y1={y(v)} y2={y(v)} stroke={dark ? '#334155' : '#e2e8f0'} strokeWidth="1" /><text x={L - 8} y={y(v) + 4} textAnchor="end" fontSize="10" fill="#94a3b8">{compact(v)}</text></g>)}
    <path d={area} fill="url(#evo-fill)" />
    {hasObjective && <path d={line('objectif')} fill="none" stroke="#94a3b8" strokeWidth="2" strokeDasharray="6 5" />}
    <path d={line('realise')} fill="none" stroke="#2563eb" strokeWidth="2.5" strokeLinejoin="round" />
    {points.map((p, i) => { const ok = Number(p.objectif) > 0 && Number(p.realise) >= Number(p.objectif); return <g key={p.mois}>
      <circle cx={x(i)} cy={y(Number(p.realise))} r="4.5" fill="#fff" stroke={Number(p.objectif) > 0 ? (ok ? '#10b981' : '#2563eb') : '#2563eb'} strokeWidth="2.5"><title>{`${moisLong(p.mois)} : ${formatNumber(Number(p.realise))} F${Number(p.objectif) > 0 ? ` · objectif ${formatNumber(Number(p.objectif))} F (${Math.round(Number(p.realise) / Number(p.objectif) * 100)} %)` : ''}`}</title></circle>
      <text x={x(i)} y={H - 8} textAnchor="middle" fontSize="11" fill="#64748b">{moisCourt(p.mois)}</text>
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

function ZoneBars({ zones, rythme, showAgency }: { zones: ZoneObjectif[]; rythme: number; showAgency: boolean }) {
  const avec = zones.filter(z => Number(z.objectif) > 0)
  const sans = zones.length - avec.length
  if (!zones.length) return <p className="mt-6 text-sm text-slate-500">Aucune zone avec objectif ou collecte ce mois-ci.</p>
  return <>
    <ul className="mt-4 grid max-h-96 gap-x-8 gap-y-3 overflow-y-auto pr-1 lg:grid-cols-2">{avec.map(z => { const t = ton(z.taux, rythme); return <li key={z.zone_id}>
      <div className="flex items-baseline justify-between gap-3 text-sm">
        <span className="min-w-0 truncate"><strong>Zone {z.zone_numero} · {z.zone_nom}</strong>{showAgency && z.agence_nom && <span className="ml-2 text-xs text-slate-400">{z.agence_nom}</span>}</span>
        <span className="shrink-0 text-xs tabular-nums text-slate-500">{compact(Number(z.realise))} / {compact(Number(z.objectif))} F · <strong className={TONS[t].text}>{z.taux === null ? '—' : formatNumber(z.taux) + ' %'}</strong></span>
      </div>
      <div className="relative mt-1.5 h-2 rounded-full bg-slate-100" aria-hidden="true">
        <div className={'h-2 rounded-full ' + TONS[t].bar} style={{ width: `${Math.min(100, Number(z.taux ?? 0))}%` }} />
        <div className="absolute -top-0.5 h-3 w-0.5 bg-slate-700/70" style={{ left: `${Math.min(100, rythme)}%` }} />
      </div>
    </li> })}</ul>
    {sans > 0 && <p className="mt-3 text-xs text-amber-700">{sans} zone(s) avec de la collecte mais sans objectif ce mois-ci.</p>}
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

export function DailyBars({ rows, period, champ = 'smart', dark = false }: { rows: ReportRow[]; period: Period; champ?: 'smart' | 'commission'; dark?: boolean }) {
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
    <svg viewBox={`0 0 ${W} ${H}`} className="mt-4 h-56 w-full" role="img" aria-label={(champ === 'commission' ? 'Commissions' : 'Collecté') + (hebdo ? ' par semaine' : ' par jour')}>
      {[0, 0.5, 1].map(f => { const v = max / 1.1 * f; return <g key={f}><line x1={L} x2={W - R} y1={y(v)} y2={y(v)} stroke={dark ? '#334155' : '#e2e8f0'} /><text x={L - 8} y={y(v) + 4} textAnchor="end" fontSize="10" fill="#94a3b8">{compact(v)}</text></g> })}
      {barres.map((x, i) => { const cx = L + slot * i + slot / 2, h = Math.max(x.smart > 0 ? 2 : 0, y(0) - y(x.smart)); return <g key={x.date}>
        {x.weekend && !hebdo && <rect x={L + slot * i} y={T} width={slot} height={H - T - B} fill={dark ? '#0f172a' : '#f8fafc'} />}
        <rect x={cx - bw / 2} y={y(0) - h} width={bw} height={h} rx={Math.min(4, bw / 3)} fill={x === meilleur && x.smart > 0 ? (dark ? '#60a5fa' : '#1e40af') : x.weekend ? (dark ? '#475569' : '#cbd5e1') : (dark ? '#1d4ed8' : '#93c5fd')}>
          <title>{`${hebdo ? 'Semaine du ' : ''}${formatDate(x.date)} : ${formatNumber(x.smart)} F · ${x.fiches} fiche(s)`}</title>
        </rect>
        {i % pas === 0 && <text x={cx} y={H - 10} textAnchor="middle" fontSize="10" fill="#64748b">{lib(x.date)}</text>}
      </g> })}
      {moyenne > 0 && <line x1={L} x2={W - R} y1={y(moyenne)} y2={y(moyenne)} stroke="#f59e0b" strokeWidth="1.5" strokeDasharray="5 4"><title>{`Moyenne : ${formatNumber(Math.round(moyenne))} F`}</title></line>}
    </svg>
    <p className={'text-xs ' + (dark ? 'text-slate-400' : 'text-slate-500')}>{hebdo ? 'Période longue : barres par semaine.' : 'Week-ends grisés.'} Moyenne {hebdo ? 'par semaine' : 'par jour ouvré'} : <strong>{formatNumber(Math.round(moyenne))} F</strong>{meilleur && meilleur.smart > 0 && <> · meilleur {hebdo ? 'semaine du' : 'jour :'} {formatDate(meilleur.date)} ({formatNumber(meilleur.smart)} F)</>}.</p>
  </>
}

export function Variation({ value, empty, dark = false, libelle = 'vs même période du mois précédent' }: { value: number | null; empty: string; dark?: boolean; libelle?: string }) {
  if (value === null) return <span className={dark ? 'text-blue-200' : 'text-slate-400'}>{empty}</span>
  const up = value >= 0
  const pill = dark ? (up ? 'bg-emerald-400/20 text-emerald-200' : 'bg-red-400/20 text-red-200') : (up ? 'bg-emerald-50 text-emerald-700' : 'bg-red-50 text-red-700')
  return <><span className={'inline-flex items-center gap-0.5 rounded-full px-2 py-0.5 font-bold ' + pill}>{up ? <ArrowUpRight size={13} /> : <ArrowDownRight size={13} />}{up ? '+' : ''}{formatNumber(value)} %</span><span className={dark ? 'text-blue-200' : 'text-slate-500'}>{libelle}</span></>
}
