'use client'
import { useEffect, useState } from 'react'
import { MapPinOff, Undo2, X } from 'lucide-react'
import { supabase } from '@/lib/supabase'
import { useTeamRpc } from '@/lib/use-team-rpc'
import { formatDate, formatNumber } from '@/lib/agent-reporting'
import { networkPanel as panel, networkInput as input, networkButton as button, type Directory } from './network-ui'

// Fiches « Sans zone » : rattachement MANUEL par collaborateur et par période (admin).
// L'historique des zones n'existant pas avant la Fiche v2, seule l'administration (avec l'agence)
// peut dire dans quelle zone travaillait le collaborateur : on choisit la période, l'agence et la zone.
type ZoneCourte = { id: string; nom: string; numero: number; agence_id: string }
type Collab = { agent_id: string; prenom: string; nom: string; role: string; actif: boolean; agence_id: string | null; agence_nom: string | null; fiches_sans_zone: number; premiere: string | null; derniere: string | null; zones: ZoneCourte[] }
type Rattachement = { id: string; agent: string; zone: string; agence: string | null; date_debut: string; date_fin: string; nb_fiches: number; commentaire: string | null; fait_le: string; fait_par: string | null; annule_le: string | null }
type Etat = { ok: true; total: number; collaborateurs: Collab[]; rattachements: Rattachement[] }

export default function FichesSansZone({ directory, revision, onAgence }: { directory: Directory; revision: number; onAgence: (agenceId: string) => void }) {
  const rpc = useTeamRpc<Etat>('fiches_sans_zone_etat', {})
  const { refresh } = rpc
  const [cible, setCible] = useState<Collab | null>(null)
  const [message, setMessage] = useState<{ ok: boolean; texte: string } | null>(null)
  const [tout, setTout] = useState(false)
  // Une affectation de zone change la liste des collaborateurs sans zone : on relit l'état.
  useEffect(() => { if (revision > 0) void refresh() }, [revision, refresh])

  const d = rpc.data
  if (rpc.error) return <p role="alert" className="rounded-xl bg-amber-50 p-4 text-sm text-amber-900">Fiches sans zone : état indisponible ({rpc.error}).</p>
  if (!d) return null

  const annuler = async (r: Rattachement) => {
    if (!window.confirm(`Annuler le rattachement de ${r.nb_fiches} fiche(s) de ${r.agent} à ${r.zone} ? Elles redeviendront « Sans zone ».`)) return
    const { data, error } = await supabase.rpc('annuler_rattachement_zone', { p_rattachement_id: r.id })
    if (error || !data?.ok) { setMessage({ ok: false, texte: data?.erreur || 'Annulation impossible.' }); return }
    setMessage({ ok: true, texte: `${formatNumber(data.nb_annulees)} fiche(s) remise(s) sans zone.` }); void refresh()
  }
  const avecFiches = d.collaborateurs.filter(c => c.fiches_sans_zone > 0)
  const sansZone = d.collaborateurs.filter(c => !c.zones.length)
  const liste = tout ? d.collaborateurs : d.collaborateurs.slice(0, 10)

  return <section className={panel} aria-labelledby="fiches-sans-zone">
    <h2 id="fiches-sans-zone" className="flex items-center gap-2 text-lg font-bold"><MapPinOff size={18} className="text-amber-600" />Fiches sans zone : {formatNumber(d.total)}</h2>
    <p className="mt-1 text-sm text-slate-500">Fiches antérieures à la zone obligatoire. Elles ne comptent dans l’objectif d’aucune zone. Rattachez-les collaborateur par collaborateur, en indiquant la période et la zone où il travaillait (à confirmer avec l’agence). Chaque rattachement est tracé et peut être annulé.</p>
    {sansZone.length > 0 && <p className="mt-3 rounded-xl bg-red-50 p-3 text-sm text-red-800"><strong>{sansZone.length} collaborateur(s) sans zone</strong> : ils ne peuvent plus saisir de fiche tant qu’une zone ne leur est pas affectée (« Affecter une zone → »).</p>}
    {message && <p role="status" className={'mt-3 rounded-xl p-3 text-sm ' + (message.ok ? 'bg-emerald-50 text-emerald-800' : 'bg-red-50 text-red-800')}>{message.texte}</p>}

    {d.collaborateurs.length > 0 ? <div className="mt-4 overflow-x-auto">
      <table className="w-full text-left text-sm">
        <thead><tr className="text-xs text-slate-500">{['Collaborateur', 'Agence actuelle', 'Zone(s) actuelle(s)', 'Fiches sans zone', 'Période', ''].map((h, i) => <th key={i} className={'border-b px-3 py-2 font-semibold ' + (i === 3 ? 'text-right' : '')}>{h}</th>)}</tr></thead>
        <tbody>{liste.map(c => <tr key={c.agent_id} className="border-b border-slate-100 last:border-0">
          <td className="px-3 py-2 font-semibold">{c.prenom} {c.nom}{c.role === 'chef' && <span className="ml-2 rounded bg-slate-100 px-1.5 py-0.5 text-[10px] text-slate-600">Chef</span>}{!c.actif && <span className="ml-2 rounded bg-slate-100 px-1.5 py-0.5 text-[10px] text-slate-600">Inactif</span>}</td>
          <td className="px-3 py-2 text-xs text-slate-600">{c.agence_nom || 'Sans agence'}</td>
          <td className="px-3 py-2 text-xs">{c.zones.length ? c.zones.map(z => `${z.nom} #${z.numero}`).join(', ') : <span className="font-semibold text-red-700">Aucune</span>}</td>
          <td className="px-3 py-2 text-right tabular-nums">{formatNumber(c.fiches_sans_zone)}</td>
          <td className="whitespace-nowrap px-3 py-2 text-xs text-slate-500">{c.premiere ? `${formatDate(c.premiere)} → ${formatDate(c.derniere!)}` : '—'}</td>
          <td className="whitespace-nowrap px-3 py-2 text-right">
            {!c.zones.length && c.agence_id && <button type="button" className="mr-3 text-xs font-semibold text-blue-700" onClick={() => onAgence(c.agence_id!)}>Affecter une zone →</button>}
            {c.fiches_sans_zone > 0 && <button type="button" className="rounded-lg bg-blue-700 px-2.5 py-1 text-xs font-semibold text-white hover:bg-blue-800" onClick={() => { setMessage(null); setCible(c) }}>Rattacher…</button>}
          </td>
        </tr>)}</tbody>
      </table>
      {d.collaborateurs.length > 10 && <button type="button" className="mt-2 text-xs font-semibold text-blue-700" onClick={() => setTout(!tout)}>{tout ? 'Réduire' : `Voir les ${d.collaborateurs.length} collaborateurs`}</button>}
      <p className="mt-2 text-xs text-slate-500">{avecFiches.length} collaborateur(s) avec des fiches sans zone.</p>
    </div> : <p className="mt-4 rounded-xl bg-emerald-50 p-3 text-sm text-emerald-800">Toutes les fiches sont rattachées à une zone et tous les collaborateurs ont une zone.</p>}

    {d.rattachements.length > 0 && <details className="mt-5">
      <summary className="cursor-pointer text-sm font-semibold">Derniers rattachements ({d.rattachements.length})</summary>
      <ul className="mt-2 divide-y divide-slate-100 text-sm">{d.rattachements.map(r => <li key={r.id} className={'flex flex-wrap items-center justify-between gap-2 py-2 ' + (r.annule_le ? 'text-slate-400 line-through' : '')}>
        <span><strong>{r.agent}</strong> → {r.zone}{r.agence ? ` (${r.agence})` : ''} · {formatNumber(r.nb_fiches)} fiche(s) du {formatDate(r.date_debut)} au {formatDate(r.date_fin)}
          <span className="block text-xs text-slate-500 no-underline">{new Date(r.fait_le).toLocaleString('fr-FR')}{r.fait_par ? ` · ${r.fait_par}` : ''}{r.commentaire ? ` · « ${r.commentaire} »` : ''}{r.annule_le ? ' · annulé' : ''}</span></span>
        {!r.annule_le && <button type="button" className="inline-flex items-center gap-1 text-xs font-semibold text-slate-600 hover:text-red-700" onClick={() => void annuler(r)}><Undo2 size={13} />Annuler</button>}
      </li>)}</ul>
    </details>}

    {cible && <RattachementDialog collab={cible} directory={directory} onClose={() => setCible(null)}
      onDone={texte => { setCible(null); setMessage({ ok: true, texte }); void refresh() }} />}
  </section>
}

type Apercu = { ok: true; zone: { id: string; nom: string; numero: number; actif: boolean; agence_nom: string | null }; agence_differente: boolean; nb: number; nb_conflits: number; premiere: string | null; derniere: string | null; total_smart: number; fiches: { fiche_id: string; date: string; statut: string; smart: number; conflit: boolean }[] }

function RattachementDialog({ collab, directory, onClose, onDone }: { collab: Collab; directory: Directory; onClose: () => void; onDone: (texte: string) => void }) {
  const zoneUnique = collab.zones.length === 1 ? collab.zones[0] : null
  const [agence, setAgence] = useState(zoneUnique?.agence_id ?? collab.agence_id ?? '')
  const [zones, setZones] = useState<{ id: string; nom: string; numero: number; actif: boolean }[]>([])
  const [zone, setZone] = useState(zoneUnique?.id ?? '')
  const [debut, setDebut] = useState(collab.premiere ?? ''), [fin, setFin] = useState(collab.derniere ?? '')
  const [commentaire, setCommentaire] = useState('')
  const [busy, setBusy] = useState(false), [erreur, setErreur] = useState('')

  useEffect(() => {
    let live = true
    if (!agence) return
    void supabase.from('zones').select('id,nom,numero,actif').eq('agence_id', agence).order('numero').then(({ data }) => { if (live) setZones(data || []) })
    return () => { live = false }
  }, [agence])
  const zonesAgence = agence ? zones : []

  const pret = !!zone && !!debut && !!fin && debut <= fin
  const apercu = useTeamRpc<Apercu>('fiches_sans_zone_apercu', { p_agent_id: collab.agent_id, p_date_debut: debut || null, p_date_fin: fin || null, p_zone_id: zone || null }, pret)
  const a = apercu.data
  useEffect(() => {
    const echap = (e: KeyboardEvent) => { if (e.key === 'Escape' && !busy) onClose() }
    window.addEventListener('keydown', echap); return () => window.removeEventListener('keydown', echap)
  }, [busy, onClose])

  const confirmer = async () => {
    setBusy(true); setErreur('')
    const { data, error } = await supabase.rpc('rattacher_fiches_zone', { p_agent_id: collab.agent_id, p_date_debut: debut, p_date_fin: fin, p_zone_id: zone, p_commentaire: commentaire || null })
    setBusy(false)
    if (error || !data?.ok) { setErreur(data?.erreur || 'Rattachement impossible. Vérifiez vos droits et réessayez.'); return }
    onDone(`${formatNumber(data.nb_rattachees)} fiche(s) de ${collab.prenom} ${collab.nom} rattachée(s) à ${a ? `${a.zone.nom} #${a.zone.numero}` : 'la zone'} (du ${formatDate(data.premiere)} au ${formatDate(data.derniere)}).`)
  }

  return <div className="fixed inset-0 z-50 flex items-center justify-center bg-slate-950/50 p-4" role="dialog" aria-modal="true" aria-labelledby="rattachement-titre" onClick={() => { if (!busy) onClose() }}>
    <div className="max-h-[90vh] w-full max-w-2xl overflow-y-auto rounded-2xl bg-white p-6 shadow-2xl" onClick={e => e.stopPropagation()}>
      <div className="flex items-start justify-between gap-3">
        <div><p className="text-xs font-bold uppercase tracking-widest text-blue-700">Rattacher des fiches sans zone</p><h2 id="rattachement-titre" className="mt-1 text-xl font-bold">{collab.prenom} {collab.nom}</h2>
          <p className="mt-1 text-sm text-slate-500">{formatNumber(collab.fiches_sans_zone)} fiche(s) sans zone{collab.premiere ? ` du ${formatDate(collab.premiere)} au ${formatDate(collab.derniere!)}` : ''}. S’il a changé de zone, faites un rattachement par période.</p></div>
        <button type="button" aria-label="Fermer" className={button} disabled={busy} onClick={onClose}><X size={16} /></button>
      </div>

      <div className="mt-5 grid gap-3 sm:grid-cols-2">
        <label className="text-sm font-medium text-slate-600">Du<input aria-label="Début" type="date" className={input + ' mt-1'} value={debut} onChange={e => setDebut(e.target.value)} /></label>
        <label className="text-sm font-medium text-slate-600">Au<input aria-label="Fin" type="date" className={input + ' mt-1'} value={fin} onChange={e => setFin(e.target.value)} /></label>
        <label className="text-sm font-medium text-slate-600">Agence
          <select aria-label="Agence" className={input + ' mt-1'} value={agence} onChange={e => { setAgence(e.target.value); setZone('') }}>
            <option value="">Choisir…</option>{directory.agencies.map(x => <option key={x.id} value={x.id}>{x.nom}{x.actif ? '' : ' · inactive'}</option>)}
          </select>
        </label>
        <label className="text-sm font-medium text-slate-600">Zone
          <select aria-label="Zone" className={input + ' mt-1'} value={zone} onChange={e => setZone(e.target.value)} disabled={!agence}>
            <option value="">Choisir…</option>{zonesAgence.map(z => <option key={z.id} value={z.id}>{z.nom} #{z.numero}{z.actif ? '' : ' · inactive'}{collab.zones.some(c => c.id === z.id) ? ' · zone actuelle' : ''}</option>)}
          </select>
        </label>
        <label className="text-sm font-medium text-slate-600 sm:col-span-2">Commentaire (facultatif)<input className={input + ' mt-1'} placeholder="Ex. : confirmé par le responsable d’agence le…" value={commentaire} onChange={e => setCommentaire(e.target.value)} maxLength={300} /></label>
      </div>
      {debut && fin && debut > fin && <p role="alert" className="mt-3 text-sm text-red-700">La date de fin doit suivre la date de début.</p>}

      {pret && <div className="mt-5 rounded-xl border border-slate-200 p-4">
        <h3 className="font-semibold">Aperçu</h3>
        {apercu.busy && !a && <p className="mt-2 text-sm text-slate-500">Calcul…</p>}
        {apercu.error && <p role="alert" className="mt-2 text-sm text-red-700">{apercu.error}</p>}
        {a && <>
          <p className="mt-2 text-sm"><strong>{formatNumber(a.nb)} fiche(s)</strong> seront rattachées à <strong>{a.zone.nom} #{a.zone.numero}</strong>{a.zone.agence_nom ? ` (agence ${a.zone.agence_nom})` : ''}{a.premiere ? `, du ${formatDate(a.premiere)} au ${formatDate(a.derniere!)}` : ''} · {formatNumber(a.total_smart)} F collectés.</p>
          {a.nb_conflits > 0 && <p className="mt-1 text-xs text-amber-800">{formatNumber(a.nb_conflits)} fiche(s) ignorée(s) : le collaborateur a déjà une fiche dans cette zone le même jour.</p>}
          {a.agence_differente && <p className="mt-1 text-xs text-amber-800">Cette zone n’appartient pas à l’agence actuelle du collaborateur : vérifiez qu’il y était bien rattaché à l’époque.</p>}
          {!a.zone.actif && <p className="mt-1 text-xs text-amber-800">Cette zone est inactive aujourd’hui.</p>}
          {a.fiches.length > 0 && <p className="mt-2 max-h-24 overflow-y-auto text-xs leading-5 text-slate-500">{a.fiches.filter(f => !f.conflit).map(f => formatDate(f.date)).join(' · ')}</p>}
        </>}
      </div>}

      {erreur && <p role="alert" className="mt-3 rounded-xl bg-red-50 p-3 text-sm text-red-800">{erreur}</p>}
      <div className="mt-5 flex justify-end gap-2">
        <button type="button" className={button} disabled={busy} onClick={onClose}>Annuler</button>
        <button type="button" className="rounded-xl bg-blue-700 px-4 py-2.5 text-sm font-semibold text-white disabled:opacity-40" disabled={busy || !a || a.nb === 0} onClick={() => void confirmer()}>{busy ? 'Rattachement…' : `Rattacher ${a ? formatNumber(a.nb) : ''} fiche(s)`}</button>
      </div>
    </div>
  </div>
}

// Contrôle de cohérence fiche ↔ zone ↔ agence (LOT R4 étape 1) : controle_coherence_fiches (admin/DG).
type Coherence = {
  ok: true; fiches_sans_agence: number; fiches_agence_incoherente: number; fiches_sans_equipe: number
  zones_hors_agence: { agent_id: string; prenom: string; nom: string; actif: boolean; agence_id: string | null; agence_nom: string | null; zone: string; zone_agence_nom: string | null }[]
}
export function CoherenceFiches({ revision, onAgence }: { revision: number; onAgence: (agenceId: string) => void }) {
  const rpc = useTeamRpc<Coherence>('controle_coherence_fiches', {})
  const { refresh } = rpc
  useEffect(() => { if (revision > 0) void refresh() }, [revision, refresh])
  const d = rpc.data
  if (rpc.error) return <p role="alert" className="rounded-xl bg-amber-50 p-4 text-sm text-amber-900">Contrôle de cohérence indisponible ({rpc.error}).</p>
  if (!d) return null
  const anomalies = d.fiches_sans_agence + d.fiches_agence_incoherente + d.zones_hors_agence.length
  return <section className={panel} aria-labelledby="coherence-fiches">
    <h2 id="coherence-fiches" className="text-lg font-bold">Contrôle de cohérence fiche · zone · agence</h2>
    <p className="mt-1 text-sm text-slate-500">L’agence d’une fiche est celle de sa zone. Une fiche est refusée si sa zone n’appartient pas à l’agence du collaborateur.</p>
    <ul className="mt-3 grid gap-2 text-sm sm:grid-cols-3">
      <li className={'rounded-xl p-3 ' + (d.fiches_sans_agence ? 'bg-red-50 text-red-800' : 'bg-emerald-50 text-emerald-800')}><strong className="tabular-nums">{formatNumber(d.fiches_sans_agence)}</strong> fiche(s) sans agence</li>
      <li className={'rounded-xl p-3 ' + (d.fiches_agence_incoherente ? 'bg-red-50 text-red-800' : 'bg-emerald-50 text-emerald-800')}><strong className="tabular-nums">{formatNumber(d.fiches_agence_incoherente)}</strong> fiche(s) dont l’agence diffère de celle de la zone</li>
      <li className="rounded-xl bg-slate-50 p-3 text-slate-700"><strong className="tabular-nums">{formatNumber(d.fiches_sans_equipe)}</strong> fiche(s) sans équipe (anciennes fiches, laissées en l’état)</li>
    </ul>
    {d.zones_hors_agence.length > 0 ? <div className="mt-4">
      <h3 className="font-semibold text-red-800">Collaborateurs affectés à une zone d’une autre agence ({d.zones_hors_agence.length})</h3>
      <p className="text-xs text-slate-500">Souvent un collaborateur muté qui a gardé une zone de son ancienne agence. Il ne peut pas saisir de fiche sur cette zone : retirez-la ou corrigez son agence.</p>
      <ul className="mt-2 divide-y divide-slate-100 text-sm">{d.zones_hors_agence.map(z => <li key={z.agent_id + z.zone} className="flex flex-wrap items-center justify-between gap-2 py-2">
        <span><strong>{z.prenom} {z.nom}</strong> · agence {z.agence_nom || 'aucune'} · zone <strong>{z.zone}</strong> de l’agence {z.zone_agence_nom || '?'}{!z.actif && <span className="ml-2 text-xs text-slate-400">inactif</span>}</span>
        {z.agence_id && <button type="button" className="text-xs font-semibold text-blue-700" onClick={() => onAgence(z.agence_id!)}>Corriger ses zones →</button>}
      </li>)}</ul>
    </div> : anomalies === 0 && <p className="mt-3 text-sm text-emerald-700">Aucune anomalie : chaque fiche avec zone porte l’agence de sa zone, et chaque collaborateur n’a que des zones de son agence.</p>}
  </section>
}
