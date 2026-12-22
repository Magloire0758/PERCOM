'use client'

import { useState, useEffect } from 'react'
import { getCurrentUserSafely, redirectToLogin, signOutAndClear, supabase } from '@/lib/supabase'
import { useRouter, useSearchParams } from 'next/navigation';
import { chargerZonesAgent, type ZoneOption } from '@/lib/zones-agent'

interface Reactivation {
  id?: string
  n_client: string
  nom_prenom: string
  produit: string
  mise: string
  nouvelle_mise: string
  montant_cotise: string
  reactif: boolean
  commentaire: string
}

interface AugmentationMise {
  id?: string
  nom_client: string
  ancienne_mise: string
  nouvelle_mise: string
  motif: string
}

interface AssuranceDetail {
  type_assurance: 'Honaméto' | 'Akofa'
  nb: string
  montant: string
}

const MAX_JOURS_RETRO = 10

interface FicheDuJour { id: string; statut_validation: string; zone_id: string | null }

const STATUT_LIBELLE: Record<string, string> = {
  en_attente: 'en attente', validee: 'validée', a_corriger: 'à corriger', rejetee: 'rejetée', annulee: 'annulée',
}

export default function FicheJournaliere() {
  const router = useRouter()
  const searchParams = useSearchParams()

  const dateParam = searchParams.get('date')
  const editParam = searchParams.get('edit')

  const [loading, setLoading] = useState(false)
  const [initLoading, setInitLoading] = useState(true)
  const [agent, setAgent] = useState<any>(null)
  const [ficheExistante, setFicheExistante] = useState<any>(null)
  const [erreurAcces, setErreurAcces] = useState('')
  const [submitted, setSubmitted] = useState(false)

  // Mode
  const isEdit = !!editParam
  const [dateFiche, setDateFiche] = useState<string>('')

  const [sectionsOuvertes, setSectionsOuvertes] = useState({
    comptes: true, montants: true, activites: true,
    depots: false, reactivations: false, augmentations: false, assurances: false,
  })

  const [form, setForm] = useState({
    comptes_ouverts_dat: '',
    montant_smart: '',
    montant_caisse: '',
    montant_surplus: '',
    montant_manquant: '',
    commission_jour: '',
    nb_clients_parcourus: '',
    nb_adhesions: '',
    nb_abonnements_lyde_cash: '',
    nb_clients_sous_pret: '',
    nb_clients_sous_pret_parcourus: '',
    montant_depot_pe: '',
    montant_depot_dat: '',
    montant_depot_dav: '',
    observations: '',
  })

  // Fiche v2 : zone figée sur la fiche (une fiche par zone et par jour pour les agents multizones).
  const [zones, setZones] = useState<ZoneOption[]>([])
  const [zoneId, setZoneId] = useState('')
  const [zoneInitiale, setZoneInitiale] = useState<string | null>(null)
  const [fichesDuJour, setFichesDuJour] = useState<FicheDuJour[]>([])

  const [reactivations, setReactivations] = useState<Reactivation[]>([])
  const [augmentations, setAugmentations] = useState<AugmentationMise[]>([])
  const [assurances, setAssurances] = useState<AssuranceDetail[]>([
    { type_assurance: 'Honaméto', nb: '', montant: '' },
    { type_assurance: 'Akofa', nb: '', montant: '' },
  ])

  const today = new Date().toISOString().split('T')[0]
  const dateMin = (() => {
    const d = new Date()
    d.setDate(d.getDate() - MAX_JOURS_RETRO)
    return d.toISOString().split('T')[0]
  })()

  // Calculs
  const montantSmart = parseFloat(form.montant_smart) || 0
  const montantCaisse = parseFloat(form.montant_caisse) || 0
  const entierOuNull = (v: string) => v.trim() === '' ? null : parseInt(v) || 0
  const sousPretTotal = entierOuNull(form.nb_clients_sous_pret)
  const sousPretParcourus = entierOuNull(form.nb_clients_sous_pret_parcourus)
  const difference = montantSmart - montantCaisse
  const montantManquant = parseFloat(form.montant_manquant) || 0
  const montantSurplus = parseFloat(form.montant_surplus) || 0
  // Les écarts sont saisis ; la différence SMART − caisse n'est qu'une aide (non bloquante).
  const ecartsIncoherents = (montantSmart > 0 || montantCaisse > 0) && Math.abs((montantManquant - montantSurplus) - difference) > 0.009
  const zonesPrises = new Set(fichesDuJour.filter(f => f.id !== editParam).map(f => f.zone_id).filter(Boolean))
  const zonesChoisissables = zones.filter(z => !zonesPrises.has(z.id) || z.id === zoneInitiale)
  const libelleZone = (id: string | null) => id ? (zones.find(z => z.id === id)?.label ?? 'Zone non affectée') : 'Sans zone'
  const totalAutresDepots = (parseFloat(form.montant_depot_pe) || 0) + (parseFloat(form.montant_depot_dat) || 0) + (parseFloat(form.montant_depot_dav) || 0)
  const totalReactivations = reactivations.reduce((s, r) => s + (parseFloat(r.montant_cotise) || 0), 0)
  const totalAssurancesNb = assurances.reduce((s, a) => s + (parseInt(a.nb) || 0), 0)
  const totalAssurancesMontant = assurances.reduce((s, a) => s + (parseFloat(a.montant) || 0), 0)

  useEffect(() => { init() }, [])

  async function init() {
    setInitLoading(true)
    const { user } = await getCurrentUserSafely()
    if (!user) { redirectToLogin(); return }
    const { data: a } = await supabase.from('agents').select('*').eq('user_id', user.id).single()
    if (
      !a ||
      !['agent', 'chef'].includes(a.role) ||
      a.statut !== 'actif' ||
      a.actif !== true
    ) {
      await signOutAndClear()
      redirectToLogin()
      return
    }
    setAgent(a)
    const zonesAgent = await chargerZonesAgent(a.id)
    setZones(zonesAgent)

    // ── MODE ÉDITION ──
    if (editParam) {
      const { data: f } = await supabase.from('fiches_journalieres')
        .select('*, reactivations(*), augmentations_mise(*), assurances_details(*)')
        .eq('id', editParam).eq('agent_id', a.id).maybeSingle()

      if (!f) { setErreurAcces('Fiche introuvable.'); setInitLoading(false); return }
      if (f.statut_validation === 'validee') {
        setErreurAcces('Cette fiche est déjà validée et ne peut plus être modifiée.')
        setInitLoading(false); return
      }

      setDateFiche(f.date)
      setZoneInitiale(f.zone_id ?? null)
      setZoneId(f.zone_id ?? '')
      const { data: memeJour } = await supabase.from('fiches_journalieres')
        .select('id, statut_validation, zone_id').eq('agent_id', a.id).eq('date', f.date)
      setFichesDuJour(memeJour || [])
      setForm({
        comptes_ouverts_dat: String(f.comptes_ouverts_dat ?? f.comptes_ouverts ?? ''),
        montant_smart: String(f.montant_smart ?? f.montant_mobilise ?? ''),
        montant_caisse: String(f.montant_caisse ?? f.montant_rapporte ?? ''),
        montant_surplus: String(f.montant_surplus ?? ''),
        montant_manquant: String(f.montant_manquant ?? ''),
        commission_jour: String(f.commission_jour ?? ''),
        nb_clients_parcourus: String(f.nb_clients_parcourus ?? ''),
        nb_adhesions: String(f.nb_adhesions ?? ''),
        nb_abonnements_lyde_cash: String(f.nb_abonnements_lyde_cash ?? ''),
        nb_clients_sous_pret: String(f.nb_clients_sous_pret ?? ''),
        nb_clients_sous_pret_parcourus: String(f.nb_clients_sous_pret_parcourus ?? ''),
        montant_depot_pe: String(f.montant_depot_pe ?? ''),
        montant_depot_dat: String(f.montant_depot_dat ?? ''),
        montant_depot_dav: String(f.montant_depot_dav ?? ''),
        observations: f.observations ?? '',
      })
      setReactivations((f.reactivations || []).filter(Boolean).map((r: any) => ({
        n_client: r.n_client ?? '', nom_prenom: r.nom_prenom ?? '', produit: r.produit ?? 'TONTINE',
        mise: String(r.mise ?? ''), nouvelle_mise: String(r.nouvelle_mise ?? ''),
        montant_cotise: String(r.montant_cotise ?? ''), reactif: r.reactif ?? true,
        commentaire: r.commentaire ?? '',
      })))
      setAugmentations((f.augmentations_mise || []).filter(Boolean).map((x: any) => ({
        nom_client: x.nom_client ?? '', ancienne_mise: String(x.ancienne_mise ?? ''),
        nouvelle_mise: String(x.nouvelle_mise ?? ''), motif: x.motif ?? 'EPARGNE',
      })))
      const assurList = (f.assurances_details || []).filter(Boolean)
      const hona = assurList.find((x: any) => x?.type_assurance === 'Honaméto')
      const akofa = assurList.find((x: any) => x?.type_assurance === 'Akofa')
      setAssurances([
        { type_assurance: 'Honaméto', nb: String(hona?.nb ?? ''), montant: String(hona?.montant ?? '') },
        { type_assurance: 'Akofa', nb: String(akofa?.nb ?? ''), montant: String(akofa?.montant ?? '') },
      ])
      if ((f.reactivations || []).length > 0) setSectionsOuvertes(p => ({ ...p, reactivations: true }))
      if ((f.augmentations_mise || []).length > 0) setSectionsOuvertes(p => ({ ...p, augmentations: true }))
      setInitLoading(false)
      return
    }

    // ── MODE CRÉATION (jour ou antérieure) ──
    const cible = dateParam || today

    if (cible > today) {
      setErreurAcces('Impossible de créer une fiche pour une date future.')
      setInitLoading(false); return
    }
    if (cible < dateMin) {
      setErreurAcces(`Vous ne pouvez pas remonter au-delà de ${MAX_JOURS_RETRO} jours.`)
      setInitLoading(false); return
    }

    setDateFiche(cible)

    const { data: duJour } = await supabase.from('fiches_journalieres')
      .select('id, statut_validation, zone_id').eq('agent_id', a.id).eq('date', cible)
    const existantes: FicheDuJour[] = duJour || []
    setFichesDuJour(existantes)

    // Une fiche sans zone occupe toute la journée ; un agent mono-zone n'a qu'une fiche par jour.
    const bloquante = existantes.find(f => f.zone_id == null) ?? (zonesAgent.length <= 1 ? existantes[0] : undefined)
    if (bloquante) {
      if (bloquante.statut_validation === 'validee') {
        setFicheExistante(bloquante)
        setErreurAcces('Une fiche validée existe déjà pour cette date.')
        setInitLoading(false); return
      }
      router.replace(`/dashboard/agent/fiche?edit=${bloquante.id}`)
      return
    }

    const libres = zonesAgent.filter(z => !existantes.some(f => f.zone_id === z.id))
    if (zonesAgent.length > 1 && libres.length === 0) {
      setErreurAcces('Vous avez déjà une fiche pour chacune de vos zones à cette date.')
      setInitLoading(false); return
    }
    setZoneId(libres.length === 1 ? libres[0].id : '')

    setInitLoading(false)
  }

  function toggleSection(key: keyof typeof sectionsOuvertes) {
    setSectionsOuvertes(p => ({ ...p, [key]: !p[key] }))
  }

  function ajouterReactivation() {
    setReactivations(prev => [...prev, {
      n_client: '', nom_prenom: '', produit: 'TONTINE',
      mise: '', nouvelle_mise: '', montant_cotise: '', reactif: true, commentaire: ''
    }])
    if (!sectionsOuvertes.reactivations) toggleSection('reactivations')
  }
  function updateReactivation(i: number, field: keyof Reactivation, v: string | boolean) {
    setReactivations(prev => prev.map((r, idx) => idx === i ? { ...r, [field]: v } : r))
  }
  function supprimerReactivation(i: number) {
    setReactivations(prev => prev.filter((_, idx) => idx !== i))
  }

  function ajouterAugmentation() {
    setAugmentations(prev => [...prev, { nom_client: '', ancienne_mise: '', nouvelle_mise: '', motif: 'EPARGNE' }])
    if (!sectionsOuvertes.augmentations) toggleSection('augmentations')
  }
  function updateAugmentation(i: number, field: keyof AugmentationMise, v: string) {
    setAugmentations(prev => prev.map((a, idx) => idx === i ? { ...a, [field]: v } : a))
  }
  function supprimerAugmentation(i: number) {
    setAugmentations(prev => prev.filter((_, idx) => idx !== i))
  }

  function updateAssurance(i: number, field: keyof AssuranceDetail, v: string) {
    setAssurances(prev => prev.map((a, idx) => idx === i ? { ...a, [field]: v } : a))
  }

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault()
    if (!agent) return
    // Zone obligatoire pour toute nouvelle fiche (contrôle aussi fait par le serveur).
    if (!isEdit && zones.length === 0) {
      alert('Aucune zone ne vous est affectée : vous ne pouvez pas enregistrer de fiche. Demandez à votre responsable de faire affecter votre zone.')
      return
    }
    const zoneObligatoire = zones.length > 1 && !(isEdit && zoneInitiale === null)
    if (zoneObligatoire && !zoneId) {
      alert('Choisissez la zone concernée par cette fiche.')
      return
    }
    if (sousPretTotal !== null && sousPretParcourus !== null && sousPretParcourus > sousPretTotal) {
      alert('Les clients sous prêt parcourus ne peuvent pas dépasser le total des clients sous prêt.')
      return
    }
    setLoading(true)

    // zone_id : envoyé à la création ; en modification seulement s'il change (fiches historiques sans zone).
    const zonePayload = !isEdit
      ? { zone_id: zoneId || null }
      : zoneId !== (zoneInitiale ?? '') ? { zone_id: zoneId || null } : {}

    const fiche = {
      date: dateFiche,
      ...zonePayload,
      comptes_ouverts_dat: parseInt(form.comptes_ouverts_dat) || 0,
      montant_smart: montantSmart,
      montant_caisse: montantCaisse,
      montant_manquant: montantManquant,
      montant_surplus: montantSurplus,
      nb_clients_sous_pret: sousPretTotal,
      nb_clients_sous_pret_parcourus: sousPretParcourus,
      commission_jour: parseFloat(form.commission_jour) || 0,
      nb_clients_parcourus: parseInt(form.nb_clients_parcourus) || 0,
      nb_adhesions: parseInt(form.nb_adhesions) || 0,
      nb_abonnements_lyde_cash: parseInt(form.nb_abonnements_lyde_cash) || 0,
      montant_depot_pe: parseFloat(form.montant_depot_pe) || 0,
      montant_depot_dat: parseFloat(form.montant_depot_dat) || 0,
      montant_depot_dav: parseFloat(form.montant_depot_dav) || 0,
      observations: form.observations || null,
    }

    const reactData = reactivations.filter(r => r.nom_prenom.trim() !== '').map(r => ({
      n_client: r.n_client || null, nom_prenom: r.nom_prenom, produit: r.produit || 'TONTINE',
      mise: parseFloat(r.mise) || 0, nouvelle_mise: parseFloat(r.nouvelle_mise) || 0,
      montant_cotise: parseFloat(r.montant_cotise) || 0, reactif: r.reactif,
      commentaire: r.commentaire || null,
    }))

    const augData = augmentations.filter(a => a.nom_client.trim() !== '').map(a => ({
      nom_client: a.nom_client, ancienne_mise: parseFloat(a.ancienne_mise) || 0,
      nouvelle_mise: parseFloat(a.nouvelle_mise) || 0, motif: a.motif || 'EPARGNE',
    }))

    const assurData = assurances.filter(a => (parseInt(a.nb) || 0) > 0).map(a => ({
      type_assurance: a.type_assurance, nb: parseInt(a.nb) || 0, montant: parseFloat(a.montant) || 0,
    }))

    const { data, error } = await supabase.rpc('enregistrer_fiche_complete', {
      p_fiche: fiche,
      p_reactivations: reactData,
      p_augmentations: augData,
      p_assurances: assurData,
      p_fiche_id: isEdit ? editParam : null,
    })

    setLoading(false)
    if (error) {
      alert('Enregistrement impossible : ' + error.message)
      return
    }
    if (!data?.ok) {
      alert(data?.erreur || data?.message || 'La fiche n’a pas pu être enregistrée.')
      return
    }
    setSubmitted(true)
  }

  // ── ÉTATS D'ATTENTE ──
  if (initLoading) return (
    <div className="min-h-screen flex items-center justify-center" style={{ backgroundColor: '#f8fafc' }}>
      <div className="text-center">
        <div className="w-10 h-10 border-4 rounded-full animate-spin mx-auto mb-4"
          style={{ borderColor: '#2A4E94', borderTopColor: 'transparent' }} />
        <p className="text-sm" style={{ color: '#818387' }}>Chargement...</p>
      </div>
    </div>
  )

  if (erreurAcces) return (
    <div className="min-h-screen flex items-center justify-center p-4" style={{ backgroundColor: '#f8fafc' }}>
      <div className="bg-white rounded-2xl shadow-sm border border-gray-100 p-6 w-full max-w-md text-center">
        <div className="text-5xl mb-4">🔒</div>
        <h2 className="text-lg font-bold mb-2" style={{ color: '#991B1B' }}>Action impossible</h2>
        <p className="text-sm mb-6" style={{ color: '#818387' }}>{erreurAcces}</p>
        {!isEdit && fichesDuJour.length > 1 && (
          <div className="mb-6 space-y-2 text-left">
            {fichesDuJour.map(f => (
              <div key={f.id} className="flex items-center justify-between gap-2 p-3 rounded-xl text-xs" style={{ backgroundColor: '#f8fafc' }}>
                <span style={{ color: '#1a1a2e' }}>{libelleZone(f.zone_id)} · {STATUT_LIBELLE[f.statut_validation] ?? f.statut_validation}</span>
                {f.statut_validation !== 'validee' && f.statut_validation !== 'annulee' && (
                  <button type="button" onClick={() => router.push(`/dashboard/agent/fiche?edit=${f.id}`)}
                    className="px-3 py-1 rounded-lg font-semibold" style={{ backgroundColor: '#EEF2FF', color: '#2A4E94' }}>Modifier</button>
                )}
              </div>
            ))}
          </div>
        )}
        <button onClick={() => router.push(agent?.role === 'chef' ? '/dashboard/chef' : '/dashboard/agent')}
          className="w-full py-3 rounded-xl text-white font-semibold text-sm"
          style={{ backgroundColor: '#2A4E94' }}>
          Retour au dashboard
        </button>
      </div>
    </div>
  )

  if (submitted) return (
    <div className="min-h-screen flex items-center justify-center p-4" style={{ backgroundColor: '#f8fafc' }}>
      <div className="bg-white rounded-2xl shadow-sm border border-gray-100 p-6 w-full max-w-md text-center">
        <div className="w-16 h-16 rounded-full flex items-center justify-center mx-auto mb-4"
          style={{ backgroundColor: '#F0FDF4' }}>
          <span className="text-3xl">✅</span>
        </div>
        <h2 className="text-xl font-bold mb-1" style={{ color: '#166534' }}>
          {isEdit ? 'Fiche modifiée !' : 'Fiche soumise !'}
        </h2>
        <p className="text-sm mb-6" style={{ color: '#818387' }}>
          {new Date(dateFiche).toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' })}
          <br />
          {isEdit ? 'Elle repart en validation.' : 'En attente de validation.'}
        </p>
        <button onClick={() => router.push(agent?.role === 'chef' ? '/dashboard/chef' : '/dashboard/agent')}
          className="w-full py-3 rounded-xl text-white font-semibold text-sm"
          style={{ backgroundColor: '#2A4E94' }}>
          Retour au dashboard
        </button>
      </div>
    </div>
  )

  const estAnterieure = dateFiche !== today

  // ── FORMULAIRE ──
  return (
    <div className="min-h-screen p-4" style={{ backgroundColor: '#f8fafc', fontFamily: 'var(--font-dm-sans)' }}>
      <div className="max-w-2xl mx-auto">

        {/* Header */}
        <div className="mb-6">
          <button onClick={() => router.push(agent?.role === 'chef' ? '/dashboard/chef' : '/dashboard/agent')}
            className="flex items-center gap-2 text-sm mb-4" style={{ color: '#818387' }}>
            ← Retour
          </button>
          <h1 className="text-2xl font-bold" style={{ color: '#2A4E94' }}>
            {isEdit ? '✏️ Modifier la fiche' : estAnterieure ? '📅 Fiche antérieure' : 'Fiche journalière'}
          </h1>
          <p className="text-sm mt-1" style={{ color: '#818387' }}>
            {new Date(dateFiche).toLocaleDateString('fr-FR', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' })}
            {agent && ` — ${agent.prenom} ${agent.nom}`}
          </p>
        </div>

        {/* Bandeaux contextuels */}
        {isEdit && (
          <div className="mb-4 p-3 rounded-xl text-xs flex items-start gap-2"
            style={{ backgroundColor: '#FEF9C3', color: '#854D0E' }}>
            <span>⚠️</span>
            <span>Après modification, cette fiche repartira en attente de validation.</span>
          </div>
        )}
        {!isEdit && estAnterieure && (
          <div className="mb-4 p-3 rounded-xl text-xs flex items-start gap-2"
            style={{ backgroundColor: '#EEF2FF', color: '#2A4E94' }}>
            <span>📅</span>
            <span>Vous saisissez une fiche pour une date antérieure.</span>
          </div>
        )}

        {!isEdit && fichesDuJour.length > 0 && (
          <div className="mb-4 p-3 rounded-xl text-xs space-y-2" style={{ backgroundColor: '#EEF2FF', color: '#2A4E94' }}>
            <div>📋 Fiche(s) déjà saisie(s) à cette date :</div>
            {fichesDuJour.map(f => (
              <div key={f.id} className="flex items-center justify-between gap-2">
                <span>{libelleZone(f.zone_id)} · {STATUT_LIBELLE[f.statut_validation] ?? f.statut_validation}</span>
                {f.statut_validation !== 'validee' && f.statut_validation !== 'annulee' && (
                  <button type="button" onClick={() => router.push(`/dashboard/agent/fiche?edit=${f.id}`)}
                    className="underline font-semibold">Modifier</button>
                )}
              </div>
            ))}
          </div>
        )}

        <form onSubmit={handleSubmit} className="space-y-4">

          {/* Zone */}
          <div className="bg-white rounded-2xl shadow-sm border border-gray-100 p-5">
            <h3 className="font-semibold text-sm mb-3" style={{ color: '#2A4E94' }}>📍 Zone</h3>
            {zones.length === 0 ? (
              <p className={isEdit ? 'text-xs' : 'text-sm font-semibold'} style={{ color: isEdit ? '#818387' : '#b91c1c' }}>
                {isEdit && zoneInitiale ? libelleZone(zoneInitiale) : 'Aucune zone ne vous est affectée : la zone est obligatoire, vous ne pouvez pas enregistrer de fiche. Demandez à votre responsable de faire affecter votre zone.'}
              </p>
            ) : zones.length === 1 && !(isEdit && zoneInitiale === null) ? (
              <p className="text-sm font-medium" style={{ color: '#1a1a2e' }}>{libelleZone(zoneInitiale ?? zones[0].id)}</p>
            ) : (
              <>
                <select value={zoneId} onChange={e => setZoneId(e.target.value)}
                  className="w-full px-4 py-3 rounded-xl border text-sm outline-none bg-white"
                  style={{ borderColor: '#e2e8f0', color: '#1a1a2e' }}>
                  {isEdit && zoneInitiale === null
                    ? <option value="">Sans zone (fiche antérieure)</option>
                    : <option value="" disabled>Choisir la zone…</option>}
                  {zoneInitiale && !zones.some(z => z.id === zoneInitiale) && (
                    <option value={zoneInitiale}>{libelleZone(zoneInitiale)}</option>
                  )}
                  {zonesChoisissables.map(z => <option key={z.id} value={z.id}>{z.label}</option>)}
                </select>
                {zones.length > 1 && (
                  <p className="text-xs mt-2" style={{ color: '#818387' }}>
                    Une fiche par zone et par jour : saisissez une fiche pour chaque zone travaillée.
                  </p>
                )}
              </>
            )}
          </div>

          {/* Comptes */}
          <SectionCard titre="🏦 Comptes" ouverte={sectionsOuvertes.comptes} onToggle={() => toggleSection('comptes')}>
            <Field label="Nb comptes ouverts" objectif="≥ 6"
              value={form.comptes_ouverts_dat}
              onChange={v => setForm(p => ({ ...p, comptes_ouverts_dat: v }))}
              type="number" placeholder="0" />
          </SectionCard>

          {/* Montants */}
          <SectionCard titre="💰 Montants collectés" ouverte={sectionsOuvertes.montants} onToggle={() => toggleSection('montants')}>
            <div className="space-y-4">
              <div className="p-3 rounded-xl text-xs" style={{ backgroundColor: '#EEF2FF', color: '#2A4E94' }}>
                ℹ️ <strong>Collecté</strong> = montant théorique collecté sur le terrain · <strong>Caisse</strong> = montant effectivement rapporté.
              </div>
              <div className="grid grid-cols-2 gap-4">
                <Field label="Montant collecté (théorique)" value={form.montant_smart}
                  onChange={v => setForm(p => ({ ...p, montant_smart: v }))} type="number" suffix="F" placeholder="0" />
                <Field label="Montant Caisse (rapporté)" value={form.montant_caisse}
                  onChange={v => setForm(p => ({ ...p, montant_caisse: v }))} type="number" suffix="F" placeholder="0" />
              </div>
              <div className="grid grid-cols-2 gap-4">
                <Field label="Montant surplus" value={form.montant_surplus}
                  onChange={v => setForm(p => ({ ...p, montant_surplus: v }))} type="number" suffix="F" placeholder="0" />
                <Field label="Manquant caisse" value={form.montant_manquant}
                  onChange={v => setForm(p => ({ ...p, montant_manquant: v }))} type="number" suffix="F" placeholder="0" />
              </div>

              {(montantSmart > 0 || montantCaisse > 0) && (
                <div className="rounded-xl p-3 text-xs space-y-2"
                  style={{ backgroundColor: ecartsIncoherents ? '#FEF9C3' : '#f8fafc', color: ecartsIncoherents ? '#854D0E' : '#818387' }}>
                  <div className="flex items-center justify-between gap-2">
                    <span>
                      Différence collecté − caisse : <strong>{Math.abs(difference).toLocaleString()} F</strong>
                      {difference > 0 ? ' (manquant)' : difference < 0 ? ' (surplus)' : ''}
                    </span>
                    {ecartsIncoherents && (
                      <button type="button" className="px-2 py-1 rounded-lg font-semibold shrink-0"
                        style={{ backgroundColor: 'white', color: '#2A4E94' }}
                        onClick={() => setForm(p => ({
                          ...p,
                          montant_manquant: String(Math.max(difference, 0)),
                          montant_surplus: String(Math.max(-difference, 0)),
                        }))}>
                        Reporter
                      </button>
                    )}
                  </div>
                  {ecartsIncoherents && (
                    <div>⚠️ Les écarts saisis ne correspondent pas à cette différence. Vérifiez avant de soumettre.</div>
                  )}
                </div>
              )}

              <Field label="Commission du jour (FCFA)" value={form.commission_jour}
                onChange={v => setForm(p => ({ ...p, commission_jour: v }))} type="number" suffix="F" placeholder="0" />
            </div>
          </SectionCard>

          {/* Activités */}
          <SectionCard titre="📋 Activités terrain" ouverte={sectionsOuvertes.activites} onToggle={() => toggleSection('activites')}>
            <div className="grid grid-cols-2 gap-4">
              <Field label="Nb clients parcourus" value={form.nb_clients_parcourus}
                onChange={v => setForm(p => ({ ...p, nb_clients_parcourus: v }))} type="number" placeholder="0" />
              <Field label="Nb d'adhésions" value={form.nb_adhesions}
                onChange={v => setForm(p => ({ ...p, nb_adhesions: v }))} type="number" placeholder="0" />
              <Field label="Nb abonnements Lydé Cash" value={form.nb_abonnements_lyde_cash}
                onChange={v => setForm(p => ({ ...p, nb_abonnements_lyde_cash: v }))} type="number" placeholder="0" />
              <Field label="Nb total clients sous prêt" value={form.nb_clients_sous_pret}
                onChange={v => setForm(p => ({ ...p, nb_clients_sous_pret: v }))} type="number" placeholder="0" />
              <Field label="Nb clients sous prêt parcourus" value={form.nb_clients_sous_pret_parcourus}
                onChange={v => setForm(p => ({ ...p, nb_clients_sous_pret_parcourus: v }))} type="number" placeholder="0" />
            </div>
          </SectionCard>

          {/* Autres dépôts */}
          <SectionCard titre="🏧 Autres dépôts"
            badge={totalAutresDepots > 0 ? totalAutresDepots.toLocaleString() + ' F' : undefined}
            ouverte={sectionsOuvertes.depots} onToggle={() => toggleSection('depots')}>
            <div className="space-y-4">
              <Field label="Montant PE (Prêt Épargne)" value={form.montant_depot_pe}
                onChange={v => setForm(p => ({ ...p, montant_depot_pe: v }))} type="number" suffix="F" placeholder="0" />
              <Field label="Montant DAT (Dépôt À Terme)" value={form.montant_depot_dat}
                onChange={v => setForm(p => ({ ...p, montant_depot_dat: v }))} type="number" suffix="F" placeholder="0" />
              <Field label="Montant DAV (Dépôt À Vue)" value={form.montant_depot_dav}
                onChange={v => setForm(p => ({ ...p, montant_depot_dav: v }))} type="number" suffix="F" placeholder="0" />
              {totalAutresDepots > 0 && (
                <div className="rounded-xl p-3 flex items-center justify-between"
                  style={{ backgroundColor: '#F0FDF4', border: '1px solid #BBF7D0' }}>
                  <span className="text-sm font-medium" style={{ color: '#166534' }}>Total autres dépôts</span>
                  <span className="font-bold" style={{ color: '#166534' }}>{totalAutresDepots.toLocaleString()} F</span>
                </div>
              )}
            </div>
          </SectionCard>

          {/* Réactivations */}
          <SectionCard titre="🔄 Réactivations"
            badge={reactivations.length > 0 ? `${reactivations.length} client(s)` : undefined}
            ouverte={sectionsOuvertes.reactivations} onToggle={() => toggleSection('reactivations')}>
            <div className="space-y-4">
              {reactivations.length === 0 ? (
                <div className="text-center py-4 text-sm" style={{ color: '#818387' }}>
                  Aucune réactivation — cliquez sur + pour en ajouter
                </div>
              ) : (
                <div className="space-y-4">
                  {reactivations.map((r, i) => (
                    <div key={i} className="rounded-2xl p-4 border" style={{ backgroundColor: '#f8fafc', borderColor: '#e2e8f0' }}>
                      <div className="flex items-center justify-between mb-3">
                        <span className="text-xs font-semibold" style={{ color: '#2A4E94' }}>Client #{i + 1}</span>
                        <button type="button" onClick={() => supprimerReactivation(i)}
                          className="w-6 h-6 rounded-full flex items-center justify-center text-xs"
                          style={{ backgroundColor: '#FEE2E2', color: '#991B1B' }}>✕</button>
                      </div>
                      <div className="grid grid-cols-2 gap-3">
                        <SmallField label="N° Client" value={r.n_client} onChange={v => updateReactivation(i, 'n_client', v)} placeholder="Ex: 001" />
                        <div>
                          <label className="text-xs font-medium mb-1 block" style={{ color: '#818387' }}>Produit</label>
                          <select value={r.produit} onChange={e => updateReactivation(i, 'produit', e.target.value)}
                            className="w-full px-3 py-2 rounded-xl border text-sm outline-none" style={{ borderColor: '#e2e8f0' }}>
                            <option value="TONTINE">TONTINE</option>
                            <option value="EPARGNE">EPARGNE</option>
                            <option value="DAT">DAT</option>
                            <option value="DAV">DAV</option>
                          </select>
                        </div>
                        <div className="col-span-2">
                          <SmallField label="Nom & Prénoms *" value={r.nom_prenom} onChange={v => updateReactivation(i, 'nom_prenom', v)} placeholder="Nom et prénoms du client" />
                        </div>
                        <SmallField label="Mise actuelle (F)" value={r.mise} onChange={v => updateReactivation(i, 'mise', v)} type="number" />
                        <SmallField label="Nouvelle mise (F)" value={r.nouvelle_mise} onChange={v => updateReactivation(i, 'nouvelle_mise', v)} type="number" />
                        <SmallField label="Montant cotisé (F)" value={r.montant_cotise} onChange={v => updateReactivation(i, 'montant_cotise', v)} type="number" />
                        <div>
                          <label className="text-xs font-medium mb-1 block" style={{ color: '#818387' }}>Réactivé ?</label>
                          <div className="flex gap-2 mt-1">
                            {[{ v: true, l: '✅ Oui' }, { v: false, l: '❌ Non' }].map(opt => (
                              <button key={String(opt.v)} type="button"
                                onClick={() => updateReactivation(i, 'reactif', opt.v)}
                                className="flex-1 py-2 rounded-xl text-xs font-semibold"
                                style={{
                                  backgroundColor: r.reactif === opt.v ? '#2A4E94' : '#f1f5f9',
                                  color: r.reactif === opt.v ? 'white' : '#818387'
                                }}>{opt.l}</button>
                            ))}
                          </div>
                        </div>
                        <div className="col-span-2">
                          <SmallField label="Commentaire" value={r.commentaire} onChange={v => updateReactivation(i, 'commentaire', v)} placeholder="Optionnel" />
                        </div>
                      </div>
                    </div>
                  ))}
                </div>
              )}
              <button type="button" onClick={ajouterReactivation}
                className="w-full py-2.5 rounded-xl text-sm font-semibold border-2 border-dashed"
                style={{ borderColor: '#2A4E94', color: '#2A4E94', backgroundColor: 'transparent' }}>
                ➕ Ajouter une réactivation
              </button>
              {reactivations.length > 0 && (
                <div className="rounded-xl p-3 flex items-center justify-between" style={{ backgroundColor: '#EEF2FF' }}>
                  <span className="text-xs font-medium" style={{ color: '#2A4E94' }}>Total montants cotisés</span>
                  <span className="font-bold text-sm" style={{ color: '#2A4E94' }}>{totalReactivations.toLocaleString()} F</span>
                </div>
              )}
            </div>
          </SectionCard>

          {/* Augmentations */}
          <SectionCard titre="📈 Augmentations de mise"
            badge={augmentations.length > 0 ? `${augmentations.length} client(s)` : undefined}
            ouverte={sectionsOuvertes.augmentations} onToggle={() => toggleSection('augmentations')}>
            <div className="space-y-4">
              {augmentations.length === 0 ? (
                <div className="text-center py-4 text-sm" style={{ color: '#818387' }}>
                  Aucune augmentation — cliquez sur + pour en ajouter
                </div>
              ) : (
                <div className="space-y-4">
                  {augmentations.map((a, i) => (
                    <div key={i} className="rounded-2xl p-4 border" style={{ backgroundColor: '#f8fafc', borderColor: '#e2e8f0' }}>
                      <div className="flex items-center justify-between mb-3">
                        <span className="text-xs font-semibold" style={{ color: '#166534' }}>Client #{i + 1}</span>
                        <button type="button" onClick={() => supprimerAugmentation(i)}
                          className="w-6 h-6 rounded-full flex items-center justify-center text-xs"
                          style={{ backgroundColor: '#FEE2E2', color: '#991B1B' }}>✕</button>
                      </div>
                      <div className="grid grid-cols-2 gap-3">
                        <div className="col-span-2">
                          <SmallField label="Nom & Prénoms client *" value={a.nom_client} onChange={v => updateAugmentation(i, 'nom_client', v)} placeholder="Nom et prénoms du client" />
                        </div>
                        <SmallField label="Ancienne mise (F)" value={a.ancienne_mise} onChange={v => updateAugmentation(i, 'ancienne_mise', v)} type="number" />
                        <SmallField label="Nouvelle mise (F)" value={a.nouvelle_mise} onChange={v => updateAugmentation(i, 'nouvelle_mise', v)} type="number" />
                        <div className="col-span-2">
                          <label className="text-xs font-medium mb-1 block" style={{ color: '#818387' }}>Motif</label>
                          <select value={a.motif} onChange={e => updateAugmentation(i, 'motif', e.target.value)}
                            className="w-full px-3 py-2 rounded-xl border text-sm outline-none" style={{ borderColor: '#e2e8f0' }}>
                            <option value="EPARGNE">EPARGNE</option>
                            <option value="BESOIN">BESOIN</option>
                            <option value="AUTRE">AUTRE</option>
                          </select>
                        </div>
                      </div>
                    </div>
                  ))}
                </div>
              )}
              <button type="button" onClick={ajouterAugmentation}
                className="w-full py-2.5 rounded-xl text-sm font-semibold border-2 border-dashed"
                style={{ borderColor: '#166534', color: '#166534', backgroundColor: 'transparent' }}>
                ➕ Ajouter une augmentation de mise
              </button>
            </div>
          </SectionCard>

          {/* Assurances */}
          <SectionCard titre="🛡️ Assurances"
            badge={totalAssurancesNb > 0 ? `${totalAssurancesNb} contrat(s)` : undefined}
            ouverte={sectionsOuvertes.assurances} onToggle={() => toggleSection('assurances')}>
            <div className="space-y-4">
              {assurances.map((a, i) => (
                <div key={i} className="rounded-2xl p-4 border" style={{ backgroundColor: '#f8fafc', borderColor: '#e2e8f0' }}>
                  <div className="font-semibold text-sm mb-3" style={{ color: i === 0 ? '#2A4E94' : '#166534' }}>
                    {i === 0 ? '🔵' : '🟢'} Assurance {a.type_assurance}
                  </div>
                  <div className="grid grid-cols-2 gap-3">
                    <SmallField label="Nombre de contrats" value={a.nb} onChange={v => updateAssurance(i, 'nb', v)} type="number" />
                    <SmallField label="Montant total (F)" value={a.montant} onChange={v => updateAssurance(i, 'montant', v)} type="number" />
                  </div>
                </div>
              ))}
              {totalAssurancesNb > 0 && (
                <div className="rounded-xl p-3 grid grid-cols-2 gap-2" style={{ backgroundColor: '#F0FDF4' }}>
                  <div className="text-center">
                    <div className="font-bold" style={{ color: '#166534' }}>{totalAssurancesNb}</div>
                    <div className="text-xs" style={{ color: '#166534' }}>Total contrats</div>
                  </div>
                  <div className="text-center">
                    <div className="font-bold" style={{ color: '#166534' }}>{totalAssurancesMontant.toLocaleString()} F</div>
                    <div className="text-xs" style={{ color: '#166534' }}>Total montant</div>
                  </div>
                </div>
              )}
            </div>
          </SectionCard>

          {/* Observations */}
          <div className="bg-white rounded-2xl shadow-sm border border-gray-100 p-5">
            <h3 className="font-semibold text-sm mb-3" style={{ color: '#2A4E94' }}>📝 Observations</h3>
            <textarea value={form.observations}
              onChange={e => setForm(p => ({ ...p, observations: e.target.value }))}
              className="w-full px-4 py-3 rounded-xl border text-sm outline-none resize-none"
              style={{ borderColor: '#e2e8f0', color: '#1a1a2e' }}
              rows={3} placeholder="Remarques, difficultés rencontrées..." />
          </div>

          {/* Récapitulatif */}
          <div className="bg-white rounded-2xl shadow-sm border border-gray-100 p-5">
            <h3 className="font-semibold text-sm mb-4" style={{ color: '#1a1a2e' }}>📊 Récapitulatif</h3>
            <div className="grid grid-cols-2 gap-2 text-xs">
              {[
                { label: 'Montant collecté', value: montantSmart.toLocaleString() + ' F', color: '#2A4E94' },
                { label: 'Montant Caisse', value: montantCaisse.toLocaleString() + ' F', color: '#2A4E94' },
                { label: '⚠️ Manquant caisse', value: montantManquant.toLocaleString() + ' F', color: montantManquant > 0 ? '#991B1B' : '#166534' },
                { label: '🔵 Surplus', value: montantSurplus.toLocaleString() + ' F', color: montantSurplus > 0 ? '#2A4E94' : '#166534' },
                { label: 'Zone', value: libelleZone(zoneId || null), color: '#1a1a2e' },
                { label: 'Clients sous prêt', value: `${form.nb_clients_sous_pret_parcourus || '0'} / ${form.nb_clients_sous_pret || '0'}`, color: sousPretTotal !== null && sousPretParcourus !== null && sousPretParcourus > sousPretTotal ? '#991B1B' : '#2A4E94' },
                { label: 'Commission', value: (parseFloat(form.commission_jour) || 0).toLocaleString() + ' F', color: '#854D0E' },
                { label: 'Comptes ouverts', value: form.comptes_ouverts_dat || '0', color: '#2A4E94' },
                { label: 'Adhésions', value: form.nb_adhesions || '0', color: '#2A4E94' },
                { label: 'Réactivations', value: reactivations.filter(r => r.nom_prenom).length, color: '#854D0E' },
                { label: 'Augm. mise', value: augmentations.filter(a => a.nom_client).length, color: '#854D0E' },
                { label: 'Assurances', value: totalAssurancesNb, color: '#2A4E94' },
                { label: 'Autres dépôts', value: totalAutresDepots.toLocaleString() + ' F', color: '#2A4E94' },
              ].map(item => (
                <div key={item.label} className="flex justify-between py-1.5 border-b" style={{ borderColor: '#f1f5f9' }}>
                  <span style={{ color: '#818387' }}>{item.label}</span>
                  <span className="font-semibold" style={{ color: item.color }}>{item.value}</span>
                </div>
              ))}
            </div>
          </div>

          {/* Soumettre */}
          <button type="submit" disabled={loading}
            className="w-full py-4 rounded-xl text-white font-semibold text-sm flex items-center justify-center gap-2"
            style={{ backgroundColor: loading ? '#818387' : '#2A4E94' }}>
            {loading ? (
              <>
                <svg className="animate-spin w-4 h-4" fill="none" viewBox="0 0 24 24">
                  <circle className="opacity-25" cx="12" cy="12" r="10" stroke="currentColor" strokeWidth="4" />
                  <path className="opacity-75" fill="currentColor" d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4z" />
                </svg>
                {isEdit ? 'Modification...' : 'Envoi...'}
              </>
            ) : (
              <>{isEdit ? '💾 Enregistrer les modifications' : 'Soumettre ma fiche →'}</>
            )}
          </button>

          <div className="h-8" />
        </form>
      </div>
    </div>
  )
}

// ── Composants ──
function SectionCard({ titre, children, ouverte, onToggle, badge }: {
  titre: string; children: React.ReactNode; ouverte: boolean; onToggle: () => void; badge?: string
}) {
  return (
    <div className="bg-white rounded-2xl shadow-sm border border-gray-100 overflow-hidden">
      <button type="button" onClick={onToggle} className="w-full px-5 py-4 flex items-center justify-between text-left">
        <div className="flex items-center gap-2">
          <h3 className="font-semibold text-sm" style={{ color: '#2A4E94' }}>{titre}</h3>
          {badge && (
            <span className="text-xs px-2 py-0.5 rounded-full font-medium"
              style={{ backgroundColor: '#EEF2FF', color: '#2A4E94' }}>{badge}</span>
          )}
        </div>
        <span className="text-sm" style={{ color: '#818387' }}>{ouverte ? '▲' : '▼'}</span>
      </button>
      {ouverte && <div className="px-5 pb-5">{children}</div>}
    </div>
  )
}

function Field({ label, value, onChange, type = 'text', suffix, objectif, placeholder }: {
  label: string; value: string; onChange: (v: string) => void
  type?: string; suffix?: string; objectif?: string; placeholder?: string
}) {
  return (
    <div>
      <div className="flex items-center justify-between mb-1.5">
        <label className="text-xs font-medium" style={{ color: '#1a1a2e' }}>{label}</label>
        {objectif && (
          <span className="text-xs px-2 py-0.5 rounded-full"
            style={{ backgroundColor: '#EEF2FF', color: '#2A4E94' }}>Obj : {objectif}</span>
        )}
      </div>
      <div className="relative">
        <input type={type} value={value} onChange={e => onChange(e.target.value)}
          min={0} placeholder={placeholder || '0'}
          className="w-full px-4 py-3 rounded-xl border text-sm outline-none transition-all"
          style={{ borderColor: '#e2e8f0', color: '#1a1a2e' }}
          onFocus={e => e.target.style.borderColor = '#2A4E94'}
          onBlur={e => e.target.style.borderColor = '#e2e8f0'} />
        {suffix && (
          <span className="absolute right-4 top-1/2 -translate-y-1/2 text-xs" style={{ color: '#818387' }}>{suffix}</span>
        )}
      </div>
    </div>
  )
}

function SmallField({ label, value, onChange, type = 'text', placeholder }: {
  label: string; value: string; onChange: (v: string) => void; type?: string; placeholder?: string
}) {
  return (
    <div>
      <label className="text-xs font-medium mb-1 block" style={{ color: '#818387' }}>{label}</label>
      <input type={type} value={value} onChange={e => onChange(e.target.value)}
        min={type === 'number' ? 0 : undefined} placeholder={placeholder || (type === 'number' ? '0' : '')}
        className="w-full px-3 py-2 rounded-xl border text-sm outline-none" style={{ borderColor: '#e2e8f0' }} />
    </div>
  )
}


