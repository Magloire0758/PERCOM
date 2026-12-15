'use client'
import { useState } from 'react'
import { RefreshCw } from 'lucide-react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatDate, formatNumber, validPeriod, monthPeriod, type ReportRow } from '@/lib/agent-reporting'
import type { FicheAvecEcart } from '@/lib/ecarts'
import { NetworkFiche, NetworkState } from './NetworkWorkspace'
import RegularisationModal from './RegularisationModal'
import { SortTh, useTri } from './SortableTh'
import { networkPanel as panel, networkInput as input, networkButton as button } from './network-ui'

// Retours RI (Lot R3) : une page de gestion par type d'écart (manquants, surplus).
// Données : ecarts_gestion (fiches validées ; périmètre du rôle appliqué par le serveur).
type TypeEcart = 'manquant' | 'surplus'
type Etat = 'ouverts' | 'soldes' | 'tous'
type CleTri = 'date' | 'collaborateur' | 'agence' | 'montant' | 'regularise' | 'restant'
type Ligne = {
  fiche_id: string; agent_id: string; nom: string; prenom: string; agence_id: string | null; agence_nom: string; equipe_nom: string | null
  date: string; zone: string | null; anciennete_jours: number; smart: number; caisse: number
  montant: number; regularise: number; restant: number; derniere_regularisation: string | null; fiche: FicheAvecEcart
}
type Tranche = { nb: number; montant: number }
type Gestion = {
  ok: true; total_filtre: number
  compteurs: { nb_ouverts: number; total_restant: number; nb_soldes: number; nb_total: number; total_saisi: number; total_regularise: number; anciennete: { j0_7: Tranche; j8_30: Tranche; j31_plus: Tranche } }
  par_collaborateur: { agent_id: string; prenom: string; nom: string; agence_nom: string; nb: number; restant: number; plus_ancien: number }[]
  lignes: Ligne[]
}
type Personne = { id: string; prenom: string; nom: string; equipe_id?: string | null }

const TEXTES: Record<TypeEcart, { titre: string; libelle: string; fond: string; barre: string }> = {
  manquant: { titre: 'Gestion des manquants', libelle: 'Manquant', fond: 'from-red-700 to-rose-950 shadow-red-900/20', barre: 'bg-red-500' },
  surplus: { titre: 'Gestion des surplus', libelle: 'Surplus', fond: 'from-amber-600 to-orange-900 shadow-amber-900/20', barre: 'bg-amber-500' },
}
const F = (v: number) => `${formatNumber(Number(v || 0))} F`

export default function GapManagement({ type, agenceId = null, equipeId = null, membreId = null, canRegularize = false, admin = false, members, teams, onChange }: {
  type: TypeEcart; agenceId?: string | null; equipeId?: string | null; membreId?: string | null
  canRegularize?: boolean; admin?: boolean; members?: Personne[]; teams?: { id: string; nom: string }[]; onChange?: () => void
}) {
  const t = TEXTES[type]
  const [etat, setEtat] = useState<Etat>('ouverts')
  const [borne, setBorne] = useState(false), [periode, setPeriode] = useState(monthPeriod)
  const [equipeLocale, setEquipeLocale] = useState(''), [membreLocal, setMembreLocal] = useState('')
  const [page, setPage] = useState(1)
  const { tri, basculer } = useTri<CleTri>({ cle: 'restant', ordre: 'desc' })
  const [selection, setSelection] = useState<string | null>(null)
  const [aRegulariser, setARegulariser] = useState<Ligne | null>(null)

  const dates = borne ? periode : null
  const valide = !dates || validPeriod(dates)
  const rpc = useTeamRpc<Gestion>('ecarts_gestion', {
    p_type: type, p_etat: etat, p_date_debut: dates?.debut ?? null, p_date_fin: dates?.fin ?? null,
    p_agence_id: agenceId, p_equipe_id: equipeLocale || equipeId, p_membre_id: membreLocal || membreId,
    p_tri: tri?.cle ?? 'restant', p_ordre: tri?.ordre ?? 'desc', p_page: page, p_taille: 20,
  }, valide)
  const d = rpc.data, c = d?.compteurs
  const lignes = d?.lignes ?? []
  const pages = Math.max(1, Math.ceil((d?.total_filtre ?? 0) / 20))
  const trierPar = (cle: CleTri) => { basculer(cle); setPage(1) }
  const membresFiltres = (members || []).filter(m => !equipeLocale || m.equipe_id === equipeLocale)
  const tauxRegularise = c && c.total_saisi > 0 ? Math.round(c.total_regularise / c.total_saisi * 1000) / 10 : null
  const tranches = c ? ([['0 à 7 jours', c.anciennete.j0_7, 'bg-slate-400'], ['8 à 30 jours', c.anciennete.j8_30, 'bg-amber-500'], ['Plus de 30 jours', c.anciennete.j31_plus, 'bg-red-600']] as const) : []

  return <div className="space-y-5">
    <section className={panel}>
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 className="text-xl font-bold">{t.titre}</h2>
          <p className="mt-1 text-sm text-slate-500">Fiches validées portant un {t.libelle.toLowerCase()} saisi · {canRegularize ? 'régularisez directement depuis la liste' : 'consultation'} · les plus gros restants en premier.</p>
        </div>
        <button type="button" className={button + ' inline-flex items-center gap-2'} onClick={() => void rpc.refresh()}><RefreshCw size={15} />Actualiser</button>
      </div>
      <div className="mt-4 flex flex-wrap items-end gap-4">
        <div role="group" aria-label="État des écarts" className="flex rounded-xl border border-slate-200 p-1">
          {([['ouverts', 'À régulariser'], ['soldes', 'Soldés'], ['tous', 'Tous']] as const).map(([id, label]) =>
            <button key={id} type="button" aria-pressed={etat === id} onClick={() => { setEtat(id); setPage(1) }}
              className={'rounded-lg px-3 py-2 text-sm font-semibold ' + (etat === id ? 'bg-blue-700 text-white' : 'text-slate-600 hover:bg-slate-100')}>{label}</button>)}
        </div>
        {teams && <label className="text-sm font-medium text-slate-600">Équipe<select aria-label="Équipe" className={input + ' mt-1 !w-auto'} value={equipeLocale} onChange={e => { setEquipeLocale(e.target.value); setMembreLocal(''); setPage(1) }}><option value="">Toutes</option>{teams.map(x => <option key={x.id} value={x.id}>{x.nom}</option>)}</select></label>}
        {members && <label className="text-sm font-medium text-slate-600">Collaborateur<select aria-label="Collaborateur" className={input + ' mt-1 !w-auto'} value={membreLocal} onChange={e => { setMembreLocal(e.target.value); setPage(1) }}><option value="">Tous</option>{membresFiltres.map(m => <option key={m.id} value={m.id}>{m.prenom} {m.nom}</option>)}</select></label>}
        <label className="flex items-center gap-2 pb-2 text-sm text-slate-600"><input type="checkbox" checked={borne} onChange={e => { setBorne(e.target.checked); setPage(1) }} />Limiter aux fiches du</label>
        {borne && (['debut', 'fin'] as const).map(k => <label key={k} className="text-sm font-medium text-slate-600">{k === 'debut' ? 'Du' : 'Au'}<input aria-label={k === 'debut' ? 'Début' : 'Fin'} type="date" className={input + ' mt-1 !w-auto'} value={periode[k]} onChange={e => { setPeriode({ ...periode, [k]: e.target.value }); setPage(1) }} /></label>)}
      </div>
    </section>

    {!valide && <p role="alert" className="text-red-700">Période invalide.</p>}
    <NetworkState busy={rpc.busy} error={rpc.error} refresh={rpc.refresh} />

    {d && c && <>
      <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
        <article className={'rounded-2xl bg-gradient-to-br p-5 text-white shadow-lg ' + t.fond}>
          <p className="text-xs font-semibold uppercase tracking-wider text-white/75">Restant à régulariser</p>
          <p className="mt-3 text-3xl font-bold tabular-nums">{formatNumber(c.total_restant)}<span className="ml-1 text-sm font-medium text-white/70">F</span></p>
          <p className="mt-2 text-xs text-white/85">{formatNumber(c.nb_ouverts)} fiche(s) à régulariser</p>
        </article>
        <article className={panel}><p className="text-xs font-semibold uppercase tracking-wider text-slate-500">{t.libelle} saisi</p><p className="mt-3 text-2xl font-bold tabular-nums">{F(c.total_saisi)}</p><p className="mt-2 text-xs text-slate-500">{formatNumber(c.nb_total)} fiche(s) concernée(s)</p></article>
        <article className={panel}><p className="text-xs font-semibold uppercase tracking-wider text-slate-500">Déjà régularisé</p><p className="mt-3 text-2xl font-bold tabular-nums">{F(c.total_regularise)}</p><p className="mt-2 text-xs text-slate-500">{tauxRegularise === null ? '—' : `${formatNumber(tauxRegularise)} % du ${t.libelle.toLowerCase()} saisi`}</p></article>
        <article className={panel}><p className="text-xs font-semibold uppercase tracking-wider text-slate-500">Fiches soldées</p><p className="mt-3 text-2xl font-bold tabular-nums">{formatNumber(c.nb_soldes)}</p><p className="mt-2 text-xs text-slate-500">entièrement régularisées</p></article>
      </div>

      <div className="grid gap-4 xl:grid-cols-2">
        <article className={panel}>
          <h3 className="font-bold">Ancienneté des restants</h3>
          <ul className="mt-4 space-y-3">{tranches.map(([label, x, couleur]) => <li key={label}>
            <div className="flex items-baseline justify-between gap-3 text-sm"><span>{label}</span><span className="tabular-nums text-slate-600"><strong className="text-slate-900">{F(x.montant)}</strong> · {formatNumber(x.nb)} fiche(s)</span></div>
            <div className="mt-1.5 h-2 rounded-full bg-slate-100" aria-hidden="true"><div className={'h-2 rounded-full ' + couleur} style={{ width: `${c.total_restant > 0 ? Math.min(100, x.montant / c.total_restant * 100) : 0}%` }} /></div>
          </li>)}</ul>
          <p className="mt-3 text-xs text-slate-500">Ancienneté = jours écoulés depuis la date de la fiche.</p>
        </article>
        <article className={panel}>
          <h3 className="font-bold">Collaborateurs les plus exposés</h3>
          {d.par_collaborateur.length ? <ul className="mt-3 divide-y divide-slate-100 text-sm">{d.par_collaborateur.map(p => <li key={p.agent_id} className="flex items-center justify-between gap-3 py-2">
            <button type="button" className="min-w-0 truncate text-left font-semibold hover:text-blue-700" disabled={!members && !!membreId} onClick={() => { if (members) { setMembreLocal(p.agent_id); setPage(1) } }}>{p.prenom} {p.nom}<span className="ml-2 text-xs font-normal text-slate-400">{p.agence_nom}</span></button>
            <span className="shrink-0 text-right tabular-nums"><strong>{F(p.restant)}</strong><span className="block text-[11px] text-slate-400">{p.nb} fiche(s) · plus ancien {p.plus_ancien} j</span></span>
          </li>)}</ul> : <p className="mt-3 text-sm text-emerald-700">Aucun restant à régulariser sur ce périmètre.</p>}
        </article>
      </div>

      <section className={panel + ' min-w-0'}>
        <h3 className="mb-3 font-bold">{formatNumber(d.total_filtre)} fiche(s) · {etat === 'ouverts' ? 'à régulariser' : etat === 'soldes' ? 'soldées' : 'toutes'}</h3>
        <div className="overflow-x-auto">
          <table className="w-full text-left text-sm">
            <thead><tr>
              <SortTh label="Date" cle="date" tri={tri} onTri={trierPar} />
              <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">Ancienneté</th>
              <SortTh label="Collaborateur" cle="collaborateur" tri={tri} onTri={trierPar} />
              <SortTh label="Agence" cle="agence" tri={tri} onTri={trierPar} />
              <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">Zone</th>
              <SortTh label={t.libelle} cle="montant" tri={tri} onTri={trierPar} align="right" />
              <SortTh label="Régularisé" cle="regularise" tri={tri} onTri={trierPar} align="right" />
              <SortTh label="Restant" cle="restant" tri={tri} onTri={trierPar} align="right" />
              <th className="whitespace-nowrap border-b px-3 py-3 text-xs font-semibold text-slate-500">Dernière régul.</th>
              <th className="border-b px-3 py-3" />
            </tr></thead>
            <tbody>
              {lignes.map(l => <tr key={l.fiche_id} className="border-b border-slate-100 last:border-0 hover:bg-slate-50">
                <td className="whitespace-nowrap px-3 py-2.5">{formatDate(l.date)}</td>
                <td className={'whitespace-nowrap px-3 py-2.5 text-xs font-semibold ' + (l.restant > 0 ? (l.anciennete_jours > 30 ? 'text-red-700' : l.anciennete_jours > 7 ? 'text-amber-700' : 'text-slate-500') : 'text-slate-400')}>{l.anciennete_jours} j</td>
                <td className="px-3 py-2.5 font-semibold">{l.prenom} {l.nom}{l.equipe_nom && <span className="block text-[11px] font-normal text-slate-400">{l.equipe_nom}</span>}</td>
                <td className="px-3 py-2.5 text-xs text-slate-600">{l.agence_nom}</td>
                <td className="px-3 py-2.5 text-xs text-slate-500">{l.zone || '—'}</td>
                <td className="whitespace-nowrap px-3 py-2.5 text-right tabular-nums">{F(l.montant)}</td>
                <td className="whitespace-nowrap px-3 py-2.5 text-right tabular-nums text-emerald-700">{F(l.regularise)}</td>
                <td className={'whitespace-nowrap px-3 py-2.5 text-right font-bold tabular-nums ' + (l.restant > 0 ? 'text-red-700' : 'text-emerald-700')}>{l.restant > 0 ? F(l.restant) : 'Soldé'}</td>
                <td className="whitespace-nowrap px-3 py-2.5 text-xs text-slate-500">{l.derniere_regularisation ? formatDate(l.derniere_regularisation.slice(0, 10)) : '—'}</td>
                <td className="whitespace-nowrap px-3 py-2.5 text-right">
                  {canRegularize && l.restant > 0 && <button type="button" className="mr-3 rounded-lg bg-blue-700 px-2.5 py-1 text-xs font-semibold text-white hover:bg-blue-800" onClick={() => setARegulariser(l)}>Régulariser</button>}
                  <button type="button" className="text-xs font-semibold text-blue-700" onClick={() => setSelection(l.fiche_id)}>Fiche →</button>
                </td>
              </tr>)}
              {lignes.length === 0 && <tr><td colSpan={10} className="px-3 py-6 text-sm text-slate-500">{etat === 'ouverts' ? `Aucun ${t.libelle.toLowerCase()} à régulariser pour cette sélection.` : 'Aucune fiche pour cette sélection.'}</td></tr>}
            </tbody>
          </table>
        </div>
        {pages > 1 && <div className="mt-4 flex items-center justify-between gap-3 text-xs"><span>Page {page} sur {pages}</span><div className="flex gap-2"><button className={button} disabled={page === 1} onClick={() => setPage(page - 1)}>Précédent</button><button className={button} disabled={page >= pages} onClick={() => setPage(page + 1)}>Suivant</button></div></div>}
      </section>
    </>}

    {selection && <NetworkFiche admin={admin} id={selection} rows={lignes as unknown as ReportRow[]} select={setSelection} close={() => setSelection(null)} onDone={() => { void rpc.refresh(); onChange?.() }} />}
    {aRegulariser && <RegularisationModal typeInitial={type}
      fiche={{ ...aRegulariser.fiche, id: aRegulariser.fiche_id, date: aRegulariser.date, agents: { nom: aRegulariser.nom, prenom: aRegulariser.prenom, agences: { nom: aRegulariser.agence_nom } } }}
      onClose={() => setARegulariser(null)} onSuccess={() => { setARegulariser(null); void rpc.refresh(); onChange?.() }} />}
  </div>
}
