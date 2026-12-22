'use client'
import { useEffect, useState } from 'react'
import { Download, RefreshCw, X } from 'lucide-react'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { couvertureSousPret, formatDate, formatNumber, monthPeriod, todayLome, validPeriod, type IntervalReport, type Period, type ReportRow } from '@/lib/agent-reporting'
import { NetworkFiche, NetworkState } from './NetworkWorkspace'
import { EtatBadge } from './ZoneDashboard'
import { SortTh, trier, useTri } from './SortableTh'
import { networkPanel as panel, networkInput as input, networkButton as button, type Directory } from './network-ui'

// Retours RI (Lot R3) : récapitulatif de toutes les données de rapport, une ligne par collaborateur
// ou par agence, sans comparaison aux objectifs. Données : rapport_recapitulatif.
type Groupement = 'collaborateur' | 'agence'
type Groupe = 'collecte' | 'ecarts' | 'clients' | 'produits' | 'suivi'
type Ligne = Record<string, string | number | boolean | null>
type Recap = { ok: true; periode: Period; groupement: Groupement; lignes: Ligne[] }

const GROUPES: [Groupe, string][] = [['collecte', 'Collecte'], ['ecarts', 'Écarts de caisse'], ['clients', 'Comptes et clients'], ['produits', 'Produits et dépôts'], ['suivi', 'Réactivations, mises, assurances']]
const COLONNES: { key: string; label: string; groupe: Groupe; money?: boolean; pct?: boolean }[] = [
  { key: 'nb_fiches', label: 'Fiches', groupe: 'collecte' },
  { key: 'jours_renseignes', label: 'Jours saisis', groupe: 'collecte' },
  { key: 'smart', label: 'Collecté', groupe: 'collecte', money: true },
  { key: 'caisse', label: 'Caisse', groupe: 'collecte', money: true },
  { key: 'commission', label: 'Commissions', groupe: 'collecte', money: true },
  { key: 'manquant', label: 'Manquant', groupe: 'ecarts', money: true },
  { key: 'surplus', label: 'Surplus', groupe: 'ecarts', money: true },
  { key: 'regularise', label: 'Régularisé', groupe: 'ecarts', money: true },
  { key: 'manquant_restant', label: 'Manquant restant', groupe: 'ecarts', money: true },
  { key: 'surplus_restant', label: 'Surplus restant', groupe: 'ecarts', money: true },
  { key: 'comptes_ouverts', label: 'Nb comptes ouverts', groupe: 'clients' },
  { key: 'comptes_actives', label: 'Comptes activés', groupe: 'clients' },
  { key: 'clients_parcourus', label: 'Clients parcourus', groupe: 'clients' },
  { key: 'clients_sous_pret', label: 'Clients sous prêt', groupe: 'clients' },
  { key: 'sous_pret_parcourus', label: 'Sous prêt parcourus', groupe: 'clients' },
  { key: 'non_parcourus', label: 'Non parcourus', groupe: 'clients' },
  { key: 'couverture', label: 'Couverture sous prêt', groupe: 'clients', pct: true },
  { key: 'adhesions', label: 'Adhésions', groupe: 'produits' },
  { key: 'lyde_cash', label: 'Lydé Cash', groupe: 'produits' },
  { key: 'depot_pe', label: 'Dépôt PE', groupe: 'produits', money: true },
  { key: 'depot_dat', label: 'Dépôt DAT', groupe: 'produits', money: true },
  { key: 'depot_dav', label: 'Dépôt DAV', groupe: 'produits', money: true },
  { key: 'reactivations_dossiers', label: 'Réactivations (dossiers)', groupe: 'suivi' },
  { key: 'reactivations_effectives', label: 'Réactivations effectives', groupe: 'suivi' },
  { key: 'reactivations_montant', label: 'Montant réactivé', groupe: 'suivi', money: true },
  { key: 'augmentations_nb', label: 'Augmentations de mise', groupe: 'suivi' },
  { key: 'augmentations_hausse', label: 'Hausse des mises', groupe: 'suivi', money: true },
  { key: 'assurances_nb', label: 'Assurances', groupe: 'suivi' },
  { key: 'assurances_montant', label: 'Montant assurances', groupe: 'suivi', money: true },
]
const couverture = (l: Ligne) => couvertureSousPret({ total_clients_sous_pret_cumul: l.clients_sous_pret_cumul ?? 0, total_sous_pret_parcourus_cumul: l.sous_pret_parcourus_cumul ?? 0 }).taux
// Non parcourus = cumul des clients sous prêt − cumul des parcourus (mêmes fiches que la couverture).
const nonParcourus = (l: Ligne) => Math.max(0, Number(l.clients_sous_pret_cumul ?? 0) - Number(l.sous_pret_parcourus_cumul ?? 0))
const valeur = (l: Ligne, key: string) => key === 'couverture' ? couverture(l) : key === 'non_parcourus' ? nonParcourus(l) : Number(l[key] ?? 0)
const decaler = (iso: string, jours: number) => { const d = new Date(iso + 'T12:00:00Z'); d.setUTCDate(d.getUTCDate() + jours); return d.toISOString().slice(0, 10) }
const STATUTS = { validees: ['validee'], toutes: ['validee', 'en_attente', 'a_corriger'] } as const

// equipeFixe (espace chef) : périmètre limité à l'équipe ; la liste des collaborateurs vient des lignes reçues
// (le serveur force de toute façon l'équipe du chef) et le filtre collaborateur s'applique localement.
export default function RecapReport({ directory = { agencies: [], teams: [], members: [] }, agenceFixe, equipeFixe, admin = false }: { directory?: Directory; agenceFixe?: string; equipeFixe?: string; admin?: boolean }) {
  const aujourdhui = todayLome()
  const [periode, setPeriode] = useState<Period>({ debut: aujourdhui, fin: aujourdhui })
  const [groupement, setGroupement] = useState<Groupement>('collaborateur')
  const [statuts, setStatuts] = useState<keyof typeof STATUTS>('toutes')
  const [agence, setAgence] = useState(''), [equipe, setEquipe] = useState(''), [membre, setMembre] = useState('')
  const [recherche, setRecherche] = useState(''), [sansFiche, setSansFiche] = useState(true)
  const [groupes, setGroupes] = useState<Set<Groupe>>(new Set(GROUPES.map(g => g[0])))
  const [fichesDe, setFichesDe] = useState<{ id: string; nom: string } | null>(null)
  const { tri, basculer, setTri } = useTri<string>({ cle: 'smart', ordre: 'desc' })

  const valide = validPeriod(periode) && (Date.parse(periode.fin) - Date.parse(periode.debut)) / 86400000 <= 366
  const agenceEffective = agenceFixe ?? (agence || null)
  const rpc = useTeamRpc<Recap>('rapport_recapitulatif', {
    p_date_debut: periode.debut, p_date_fin: periode.fin, p_groupement: groupement,
    p_agence_id: agenceEffective, p_equipe_id: equipeFixe ?? (equipe || null), p_membre_id: equipeFixe ? null : membre || null, p_statuts: [...STATUTS[statuts]],
  }, valide)

  const parCollab = groupement === 'collaborateur'
  const colonnes = COLONNES.filter(c => groupes.has(c.groupe))
  const teams = directory.teams.filter(t => !agenceEffective || t.agence_id === agenceEffective)
  const members = equipeFixe
    ? (rpc.data?.lignes ?? []).map(l => ({ id: String(l.agent_id), prenom: String(l.prenom), nom: String(l.nom), role: String(l.role) })).sort((a, b) => `${a.nom} ${a.prenom}`.localeCompare(`${b.nom} ${b.prenom}`, 'fr'))
    : directory.members.filter(m => (!agenceEffective || m.agence_id === agenceEffective) && (!equipe || m.equipe_id === equipe) && ['agent', 'chef'].includes(m.role))
  const q = recherche.trim().toLocaleLowerCase('fr')
  const lignes = (rpc.data?.lignes ?? [])
    .filter(l => !equipeFixe || !membre || l.agent_id === membre)
    .filter(l => sansFiche || Number(l.nb_fiches) > 0)
    .filter(l => !q || (parCollab ? `${l.prenom} ${l.nom} ${l.agence_nom ?? ''} ${l.equipe_nom ?? ''}` : String(l.agence_nom ?? '')).toLocaleLowerCase('fr').includes(q))
  const triees = trier(lignes, tri, (l, cle) => cle === 'nom' ? `${l.nom} ${l.prenom}` : cle === 'agence_nom' || cle === 'equipe_nom' ? String(l[cle] ?? '') : cle === 'etat' ? (parCollab ? (l.actif ? 'Actif' : 'Inactif') : (l.agence_actif ? 'Actif' : 'Inactif')) : cle === 'derniere_fiche' ? String(l.derniere_fiche ?? '') : valeur(l, cle))
  const total = (key: string) => lignes.reduce((s, l) => s + (key === 'non_parcourus' ? nonParcourus(l) : Number(l[key] ?? 0)), 0)
  const totalCouverture = couvertureSousPret({ total_clients_sous_pret_cumul: total('clients_sous_pret_cumul'), total_sous_pret_parcourus_cumul: total('sous_pret_parcourus_cumul') }).taux
  const sansFicheNb = (rpc.data?.lignes ?? []).filter(l => parCollab && Number(l.nb_fiches) === 0).length
  const cellule = (c: typeof COLONNES[number], v: number | null) => v === null ? '—' : c.pct ? `${formatNumber(v)} %` : c.money ? `${formatNumber(v)} F` : formatNumber(v)

  const exporter = () => {
    const ident = parCollab ? [['Collaborateur', (l: Ligne) => `${l.prenom} ${l.nom}`], ['Rôle', (l: Ligne) => l.role === 'chef' ? 'Chef' : 'Agent'], ['Agence', (l: Ligne) => l.agence_nom ?? ''], ['Équipe', (l: Ligne) => l.equipe_nom ?? ''], ['État', (l: Ligne) => l.actif ? 'Actif' : 'Inactif'], ['Dernière fiche', (l: Ligne) => l.derniere_fiche ?? '']] as const
      : [['Agence', (l: Ligne) => l.agence_nom ?? 'Sans agence'], ['Collaborateurs actifs', (l: Ligne) => l.nb_collaborateurs_actifs ?? 0], ['Avec fiche', (l: Ligne) => l.nb_collaborateurs_avec_fiche ?? 0]] as const
    const esc = (v: unknown) => { const s = String(v ?? ''); return /[;"\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s }
    const lignesCsv = [[...ident.map(i => i[0]), ...colonnes.map(c => c.label + (c.money ? ' (F)' : c.pct ? ' (%)' : ''))].map(esc).join(';'),
      ...triees.map(l => [...ident.map(i => i[1](l)), ...colonnes.map(c => { const v = valeur(l, c.key); return v === null ? '' : String(v).replace('.', ',') })].map(esc).join(';'))]
    const blob = new Blob(['﻿' + lignesCsv.join('\r\n')], { type: 'text/csv;charset=utf-8' })
    const url = URL.createObjectURL(blob), a = document.createElement('a')
    a.href = url; a.download = `recapitulatif_${groupement}_${periode.debut}_${periode.fin}.csv`; a.click()
    setTimeout(() => URL.revokeObjectURL(url), 60_000)
  }

  const raccourcis: [string, Period][] = [
    ['Aujourd’hui', { debut: aujourdhui, fin: aujourdhui }],
    ['Hier', { debut: decaler(aujourdhui, -1), fin: decaler(aujourdhui, -1) }],
    ['Cette semaine', { debut: decaler(aujourdhui, -((new Date(aujourdhui + 'T12:00:00Z').getUTCDay() + 6) % 7)), fin: aujourdhui }],
    ['Ce mois', monthPeriod()],
  ]

  return <div className="space-y-5">
    <section className={panel}>
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h2 className="text-xl font-bold">Rapport récapitulatif</h2>
          <p className="mt-1 text-sm text-slate-500">Toutes les données des fiches, {parCollab ? 'par collaborateur' : 'par agence'}, sans comparaison aux objectifs. Par défaut : la journée en cours.</p>
        </div>
        <div className="flex flex-wrap items-center gap-2">
          {!agenceFixe && !equipeFixe && <div role="group" aria-label="Regroupement" className="flex rounded-xl border border-slate-200 p-1">
            {([['collaborateur', 'Par collaborateur'], ['agence', 'Par agence']] as const).map(([id, label]) =>
              <button key={id} type="button" aria-pressed={groupement === id} onClick={() => { setGroupement(id); setTri({ cle: 'smart', ordre: 'desc' }) }}
                className={'rounded-lg px-3 py-2 text-sm font-semibold ' + (groupement === id ? 'bg-blue-700 text-white' : 'text-slate-600 hover:bg-slate-100')}>{label}</button>)}
          </div>}
          <button type="button" className={button + ' inline-flex items-center gap-2'} onClick={() => void rpc.refresh()}><RefreshCw size={15} />Actualiser</button>
          <button type="button" className={button + ' inline-flex items-center gap-2'} disabled={!rpc.data || !triees.length} onClick={exporter}><Download size={15} />Exporter (Excel / CSV)</button>
        </div>
      </div>

      <div className="mt-5 grid gap-3 sm:grid-cols-2 xl:grid-cols-6">
        <label className="text-sm font-medium text-slate-600">Du<input aria-label="Début" type="date" className={input + ' mt-1'} value={periode.debut} onChange={e => setPeriode({ ...periode, debut: e.target.value })} /></label>
        <label className="text-sm font-medium text-slate-600">Au<input aria-label="Fin" type="date" className={input + ' mt-1'} value={periode.fin} onChange={e => setPeriode({ ...periode, fin: e.target.value })} /></label>
        <label className="text-sm font-medium text-slate-600">Fiches
          <select aria-label="Statuts des fiches" className={input + ' mt-1'} value={statuts} onChange={e => setStatuts(e.target.value as keyof typeof STATUTS)}>
            <option value="toutes">Toutes les fiches saisies</option><option value="validees">Fiches validées uniquement</option>
          </select>
        </label>
        {!agenceFixe && !equipeFixe && <label className="text-sm font-medium text-slate-600">Agence
          <select aria-label="Agence" className={input + ' mt-1'} value={agence} onChange={e => { setAgence(e.target.value); setEquipe(''); setMembre('') }}>
            <option value="">Toutes</option>{directory.agencies.map(a => <option key={a.id} value={a.id}>{a.nom}</option>)}
          </select>
        </label>}
        {!equipeFixe && <label className="text-sm font-medium text-slate-600">Équipe
          <select aria-label="Équipe" className={input + ' mt-1'} value={equipe} onChange={e => { setEquipe(e.target.value); setMembre('') }}>
            <option value="">Toutes</option>{teams.map(t => <option key={t.id} value={t.id}>{t.nom}</option>)}
          </select>
        </label>}
        <label className="text-sm font-medium text-slate-600">Collaborateur
          <select aria-label="Collaborateur" className={input + ' mt-1'} value={membre} onChange={e => setMembre(e.target.value)}>
            <option value="">Tous</option>{members.map(m => <option key={m.id} value={m.id}>{m.prenom} {m.nom}{m.role === 'chef' ? ' · Chef' : ''}</option>)}
          </select>
        </label>
      </div>
      <div className="mt-3 flex flex-wrap items-center gap-2">
        {raccourcis.map(([label, p]) => <button key={label} type="button" onClick={() => setPeriode(p)}
          className={'rounded-full border px-3 py-1 text-xs font-semibold ' + (p.debut === periode.debut && p.fin === periode.fin ? 'border-blue-700 bg-blue-700 text-white' : 'border-slate-200 text-slate-600 hover:bg-slate-100')}>{label}</button>)}
        <input aria-label="Rechercher" placeholder={parCollab ? 'Rechercher un collaborateur…' : 'Rechercher une agence…'} className={input + ' ml-auto !w-64'} value={recherche} onChange={e => setRecherche(e.target.value)} />
      </div>
      <div className="mt-4 flex flex-wrap items-center gap-x-5 gap-y-2 text-sm text-slate-600">
        <span className="font-medium">Colonnes :</span>
        {GROUPES.map(([id, label]) => <label key={id} className="flex items-center gap-1.5"><input type="checkbox" checked={groupes.has(id)} onChange={e => setGroupes(prev => { const n = new Set(prev); if (e.target.checked) n.add(id); else n.delete(id); return n })} />{label}</label>)}
        {parCollab && <label className="ml-auto flex items-center gap-1.5"><input type="checkbox" checked={sansFiche} onChange={e => setSansFiche(e.target.checked)} />Afficher les collaborateurs sans fiche{rpc.data ? ` (${sansFicheNb})` : ''}</label>}
      </div>
    </section>

    {!valide && <p role="alert" className="text-red-700">Choisissez une période valide (366 jours au plus).</p>}
    <NetworkState busy={rpc.busy} error={rpc.error} refresh={rpc.refresh} />

    {rpc.data && <section className={panel + ' min-w-0'}>
      <div className="mb-3 flex flex-wrap items-baseline justify-between gap-2">
        <h3 className="font-bold">{formatNumber(lignes.length)} {parCollab ? 'collaborateur(s)' : 'agence(s)'} · du {formatDate(periode.debut)} au {formatDate(periode.fin)}</h3>
        <span className={'rounded-full px-3 py-1 text-xs font-bold ' + (statuts === 'toutes' ? 'bg-amber-100 text-amber-900' : 'bg-emerald-50 text-emerald-800')}>{statuts === 'toutes' ? 'Toutes les fiches saisies (y compris non validées)' : 'Fiches validées uniquement'}</span>
      </div>
      <div className="max-h-[70vh] overflow-auto rounded-xl border border-slate-100">
        <table className="w-full text-left text-sm">
          <thead className="sticky top-0 z-20 bg-white"><tr>
            {parCollab ? <>
              <SortTh label="Collaborateur" cle="nom" tri={tri} onTri={basculer} className="sticky left-0 z-30 bg-white" />
              <SortTh label="Agence" cle="agence_nom" tri={tri} onTri={basculer} />
              <SortTh label="Équipe" cle="equipe_nom" tri={tri} onTri={basculer} />
              <SortTh label="État" cle="etat" tri={tri} onTri={basculer} />
              <SortTh label="Dernière fiche" cle="derniere_fiche" tri={tri} onTri={basculer} />
            </> : <>
              <SortTh label="Agence" cle="agence_nom" tri={tri} onTri={basculer} className="sticky left-0 z-30 bg-white" />
              <SortTh label="État" cle="etat" tri={tri} onTri={basculer} />
              <SortTh label="Collab. actifs" cle="nb_collaborateurs_actifs" tri={tri} onTri={basculer} align="right" />
              <SortTh label="Avec fiche" cle="nb_collaborateurs_avec_fiche" tri={tri} onTri={basculer} align="right" />
            </>}
            {colonnes.map(c => <SortTh key={c.key} label={c.label} cle={c.key} tri={tri} onTri={basculer} align="right" />)}
            <th className="border-b px-3 py-3" />
          </tr></thead>
          <tbody>
            {triees.map(l => { const id = String(parCollab ? l.agent_id : l.agence_id ?? 'sans'); const vide = Number(l.nb_fiches) === 0; return <tr key={id} className={'border-b border-slate-100 hover:bg-slate-50 ' + (vide ? 'text-slate-400' : '')}>
              {parCollab ? <>
                <td className="sticky left-0 z-10 whitespace-nowrap bg-white px-3 py-2.5 font-semibold text-slate-900">{String(l.prenom)} {String(l.nom)}{l.role === 'chef' && <span className="ml-2 rounded bg-slate-100 px-1.5 py-0.5 text-[10px] font-semibold text-slate-600">Chef</span>}</td>
                <td className="whitespace-nowrap px-3 py-2.5 text-xs">{String(l.agence_nom ?? 'Sans agence')}</td>
                <td className="whitespace-nowrap px-3 py-2.5 text-xs">{String(l.equipe_nom ?? 'Sans équipe')}</td>
                <td className="px-3 py-2.5"><EtatBadge actif={Boolean(l.actif)} /></td>
                <td className="whitespace-nowrap px-3 py-2.5 text-xs">{l.derniere_fiche ? formatDate(String(l.derniere_fiche)) : <span className="text-amber-700">Aucune</span>}</td>
              </> : <>
                <td className="sticky left-0 z-10 whitespace-nowrap bg-white px-3 py-2.5 font-semibold text-slate-900">{String(l.agence_nom ?? 'Sans agence')}</td>
                <td className="px-3 py-2.5"><EtatBadge actif={l.agence_actif === null ? null : Boolean(l.agence_actif)} /></td>
                <td className="px-3 py-2.5 text-right tabular-nums">{formatNumber(Number(l.nb_collaborateurs_actifs ?? 0))}</td>
                <td className="px-3 py-2.5 text-right tabular-nums">{formatNumber(Number(l.nb_collaborateurs_avec_fiche ?? 0))}</td>
              </>}
              {colonnes.map(c => <td key={c.key} className={'whitespace-nowrap px-3 py-2.5 text-right tabular-nums ' + (c.key === 'smart' ? 'font-semibold text-slate-900' : '')}>{cellule(c, valeur(l, c.key))}</td>)}
              <td className="whitespace-nowrap px-3 py-2.5 text-right">
                {parCollab
                  ? !vide && <button type="button" className="text-xs font-semibold text-blue-700" onClick={() => setFichesDe({ id: String(l.agent_id), nom: `${l.prenom} ${l.nom}` })}>Fiches →</button>
                  : !agenceFixe && <button type="button" className="text-xs font-semibold text-blue-700" onClick={() => { setAgence(l.agence_id ? String(l.agence_id) : ''); setGroupement('collaborateur'); setTri({ cle: 'smart', ordre: 'desc' }) }}>Collaborateurs →</button>}
              </td>
            </tr> })}
            {triees.length === 0 && <tr><td colSpan={colonnes.length + 6} className="px-3 py-6 text-sm text-slate-500">Aucune donnée pour cette sélection.</td></tr>}
          </tbody>
          {triees.length > 0 && <tfoot className="sticky bottom-0 bg-slate-50"><tr className="border-t-2 border-slate-300 font-semibold">
            <td className="sticky left-0 z-10 bg-slate-50 px-3 py-3">Total</td>
            {Array.from({ length: parCollab ? 4 : 3 }, (_, i) => <td key={i} className="px-3 py-3 text-right tabular-nums">{!parCollab && i === 1 ? formatNumber(total('nb_collaborateurs_actifs')) : !parCollab && i === 2 ? formatNumber(total('nb_collaborateurs_avec_fiche')) : ''}</td>)}
            {colonnes.map(c => <td key={c.key} className="whitespace-nowrap px-3 py-3 text-right tabular-nums">{c.key === 'jours_renseignes' ? '—' : cellule(c, c.key === 'couverture' ? totalCouverture : total(c.key))}</td>)}
            <td />
          </tr></tfoot>}
        </table>
      </div>
      <p className="mt-3 text-xs text-slate-500">Clients sous prêt = stock (dernière valeur saisie par zone). Couverture = parcourus ÷ clients sous prêt, cumulés sur les fiches ; Non parcourus = clients sous prêt − parcourus, cumulés sur les mêmes fiches. « Jours saisis » = journées distinctes avec au moins une fiche. Cliquez sur un titre de colonne pour trier.</p>
    </section>}

    {fichesDe && <FichesCollaborateur agentId={fichesDe.id} nom={fichesDe.nom} periode={periode} statuts={[...STATUTS[statuts]]} admin={admin} onClose={() => setFichesDe(null)} />}
  </div>
}

// Fiches d'un collaborateur sur la période (rapport_intervalle), avec accès au détail de chaque fiche.
function FichesCollaborateur({ agentId, nom, periode, statuts, admin, onClose }: { agentId: string; nom: string; periode: Period; statuts: string[]; admin: boolean; onClose: () => void }) {
  const rpc = useTeamRpc<IntervalReport>('rapport_intervalle', { p_agent_id: agentId, p_date_debut: periode.debut, p_date_fin: periode.fin, p_statuts: statuts })
  const [selection, setSelection] = useState<string | null>(null)
  const [prenomSeul, ...reste] = nom.split(' ')
  const rows: ReportRow[] = (rpc.data?.lignes ?? []).filter(l => l.fiche_id).map(l => ({ ...l, prenom: prenomSeul, nom: reste.join(' ') }))
  useEffect(() => {
    const echap = (e: KeyboardEvent) => { if (e.key === 'Escape' && !selection) onClose() }
    window.addEventListener('keydown', echap); return () => window.removeEventListener('keydown', echap)
  }, [onClose, selection])
  const statutLabel: Record<string, string> = { validee: 'Validée', en_attente: 'En attente', a_corriger: 'À corriger' }
  return <div className="fixed inset-0 z-50 flex justify-end bg-slate-950/50" role="dialog" aria-modal="true" aria-label={`Fiches de ${nom}`} onClick={onClose}>
    <div className="flex h-full w-full max-w-3xl flex-col bg-slate-50 shadow-2xl" onClick={e => e.stopPropagation()}>
      <header className="flex items-start justify-between gap-3 border-b border-slate-200 bg-white p-5">
        <div><p className="text-xs font-bold uppercase tracking-widest text-blue-700">Fiches du collaborateur</p><h2 className="mt-1 text-xl font-bold">{nom}</h2><p className="mt-1 text-sm text-slate-500">Du {formatDate(periode.debut)} au {formatDate(periode.fin)}</p></div>
        <button type="button" aria-label="Fermer" className={button} onClick={onClose}><X size={16} /></button>
      </header>
      <div className="min-h-0 flex-1 overflow-y-auto p-5">
        <NetworkState busy={rpc.busy} error={rpc.error} refresh={rpc.refresh} />
        {rpc.data && <div className={panel}><table className="w-full text-left text-sm">
          <thead><tr className="text-xs text-slate-500">{['Date', 'Zone', 'Statut', 'Collecté', 'Caisse', 'Commission', ''].map((h, i) => <th key={i} className={'border-b px-3 py-2 font-semibold ' + (i >= 3 && i <= 5 ? 'text-right' : '')}>{h}</th>)}</tr></thead>
          <tbody>{rows.map(r => <tr key={String(r.fiche_id)} className="border-b border-slate-100 last:border-0 hover:bg-slate-50">
            <td className="whitespace-nowrap px-3 py-2.5">{formatDate(String(r.date))}</td>
            <td className="px-3 py-2.5 text-xs text-slate-500">{String(r.zone ?? '—')}</td>
            <td className="px-3 py-2.5 text-xs">{statutLabel[String(r.statut)] || String(r.statut)}</td>
            <td className="whitespace-nowrap px-3 py-2.5 text-right tabular-nums">{formatNumber(Number(r.smart ?? 0))} F</td>
            <td className="whitespace-nowrap px-3 py-2.5 text-right tabular-nums">{formatNumber(Number(r.caisse ?? 0))} F</td>
            <td className="whitespace-nowrap px-3 py-2.5 text-right tabular-nums">{formatNumber(Number(r.commission ?? 0))} F</td>
            <td className="px-3 py-2.5 text-right"><button type="button" className="text-xs font-semibold text-blue-700" onClick={() => setSelection(String(r.fiche_id))}>Consulter →</button></td>
          </tr>)}{rows.length === 0 && <tr><td colSpan={7} className="px-3 py-6 text-sm text-slate-500">Aucune fiche sur la période.</td></tr>}</tbody>
        </table></div>}
      </div>
      {/* Dans le panneau : les clics du détail ne ferment pas la liste. */}
      {selection && <NetworkFiche admin={admin} id={selection} rows={rows} select={setSelection} close={() => setSelection(null)} onDone={() => void rpc.refresh()} />}
    </div>
  </div>
}
