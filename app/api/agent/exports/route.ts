import { consolidatedArgs, consolidatedModel, validObjectiveSelection, validObjectiveReport, objectivePeriod, type ConsolidatedReport } from '@/lib/consolidated-objectives'
import { validNetworkSections, selectNetworkSections, validAgencySections, selectAgencySections } from '@/lib/network-export-sections'
import { networkModel, networkArgs, validNetworkFilters, NO_ATTACHMENT, type NetworkNames, type NetworkReport } from '@/lib/network-reporting'
import { teamModel, type TeamReport } from '@/lib/team-reporting'
import { agencyModel, type AgencyReport } from '@/lib/agency-reporting'
import { createClient } from '@supabase/supabase-js'
import { assertRpc, checkReport, METRICS, STATUTS, todayLome, validPeriod, type Comparison, type DailyReport, type IntervalReport, type Objectives, type Regularity, type ReportRow, type Statut } from '@/lib/agent-reporting'
import { dailyModel, intervalModel, type ExportModel, type Section } from '@/lib/agent-export-model'
import { renderAgentExcel, renderAgentPdf } from '@/lib/agent-export-render'

export const runtime = 'nodejs'
export const dynamic = 'force-dynamic'
const headers = { 'Cache-Control': 'private, no-store, max-age=0', 'X-Content-Type-Options': 'nosniff', Vary: 'Authorization' }
function fail(error: string, status: number) { return Response.json({ error }, { status, headers }) }

export async function POST(request: Request) {
  try { return await exportRequest(request) }
  catch { return fail('Service temporairement indisponible. Réessayez.', 503) }
}

async function exportRequest(request: Request) {
  const token = request.headers.get('Authorization')?.match(/^Bearer (.+)$/)?.[1]
  if (!token) return fail('Session requise.', 401)
  const url = process.env.NEXT_PUBLIC_SUPABASE_URL
  const key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
  if (!url || !key) return fail('Configuration serveur indisponible.', 503)
  const client = createClient(url, key, { global: { headers: { Authorization: `Bearer ${token}` } }, auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } })
  const { data: auth, error: authError } = await client.auth.getUser(token)
  if (authError || !auth.user) return fail('Session expirée. Reconnectez-vous.', 401)
  const { data: agent, error: agentError } = await client.from('agents').select('id, role, actif, statut').eq('user_id', auth.user.id).single()
  if (agentError || !agent || !['agent', 'chef', 'responsable', 'dg', 'admin'].includes(agent.role) || agent.actif !== true || agent.statut !== 'actif') return fail('Compte actif autorisé requis.', 403)
  let body
  try { body = await request.json() } catch { return fail('Requête invalide.', 400) }
  if (!body || !['pdf', 'xlsx'].includes(body.format) || !['fiche', 'intervalle', 'statistiques', 'equipe', 'agence', 'reseau', 'objectifs_consolides', 'tableau_bord_zone'].includes(body.type)) return fail('Format ou rapport invalide.', 400)
  if (body.type === 'objectifs_consolides' && !['responsable','dg','admin'].includes(agent.role)) return fail('Compte gestionnaire requis.', 403)
  if (body.type === 'equipe' && !['chef', 'responsable', 'dg', 'admin'].includes(agent.role)) return fail('Compte chef ou responsable requis.', 403)
  if (body.type === 'agence' && !['responsable', 'dg', 'admin'].includes(agent.role)) return fail('Compte responsable requis.', 403)
  if (body.type === 'reseau' && !['dg', 'admin'].includes(agent.role)) return fail('Compte direction requis.', 403)
  if (body.sections !== undefined && !(body.type === 'reseau' ? validNetworkSections(body.sections) : body.type === 'agence' ? validAgencySections(body.sections) : false)) return fail('Choisissez au moins une section valide, sans doublon.', 400)
  // An agent always exports self; a chef may choose a target, authorized by each RPC.
  const target = ['chef', 'responsable', 'dg', 'admin'].includes(agent.role) && body.agentId !== undefined ? body.agentId : agent.id
  if (typeof target !== 'string' || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(target)) return fail('Identifiant membre invalide.', 400)
  try {
    let model: ExportModel
    let suffix: string
    if (body.type === 'fiche') {
      if (typeof body.ficheId !== 'string' || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(body.ficheId)) return fail('Identifiant de fiche invalide.', 400)
      const result = await client.rpc('rapport_fiche_journaliere', { p_fiche_id: body.ficheId })
      const report = assertRpc<DailyReport>(result.data, result.error)
      model = dailyModel(report); suffix = report.entete.date
    } else if (body.type === 'tableau_bord_zone') {
      const uuid = (v: unknown) => v === undefined || v === null || v === '' || (typeof v === 'string' && /^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(v))
      const indicators: Record<string, [string, boolean]> = { cible_montant_smart: ['Collecté', true], cible_commissions: ['Commission', true], cible_adhesions: ['Adhésion Tontine', false], cible_reactivations_nb: ['Réactivation', false], cible_comptes_dat: ['Ouverture de compte', false], cible_depot_pe: ['Plan Épargne', true], cible_assurances_nb: ['Assurances', false] }
      if (typeof body.champ !== 'string' || !indicators[body.champ]) return fail('Indicateur invalide.', 400)
      if (!['journalier', 'mensuel', 'annuel'].includes(body.periodicite) || typeof body.dateReference !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(body.dateReference) || !Number.isFinite(Date.parse(body.dateReference))) return fail('Période invalide.', 400)
      if (![body.agenceId, body.equipeId, body.membreId].every(uuid)) return fail('Périmètre invalide.', 400)
      if (body.groupement !== undefined && !['collaborateur', 'zone'].includes(body.groupement)) return fail('Vue invalide.', 400)
      const parZone = body.groupement === 'zone'
      const result = await client.rpc('objectifs_tableau_bord_zone', { p_champ: body.champ, p_periodicite: body.periodicite, p_date_reference: body.dateReference, p_agence_id: body.agenceId || null, p_equipe_id: body.equipeId || null, p_agent_id: body.membreId || null, p_inclure_bloques: body.inclureBloques !== false, p_statuts: ['validee'], ...(parZone ? { p_groupement: 'zone' } : {}) })
      type Intervenant = { prenom: string; nom: string; realise: number; part: number | null }
      type Contribution = { zone_nom: string; zone_numero: number | null; realise: number; part: number | null; realise_zone: number; objectif_zone: number; taux_zone: number | null }
      type Ligne = { actif?: boolean; zone_actif?: boolean | null; prenom?: string; nom?: string; zones?: string[]; zone_id?: string | null; zone_nom?: string; zone_numero?: number | null; collaborateurs?: string[]; intervenants?: Intervenant[]; contributions?: Contribution[]; agence_nom: string | null; objectif: number; realise: number; taux: number | null; ecart: number; autres_ecarts: number; nb_regularisations: number }
      const data = assertRpc<{ ok: true; lignes: Ligne[]; total: { objectif: number; realise: number; ecart: number; taux: number | null } }>(result.data, result.error)
      const [label, money] = indicators[body.champ]
      const perLabel = body.periodicite === 'journalier' ? `Jour ${body.dateReference}` : body.periodicite === 'annuel' ? `Année ${body.dateReference.slice(0, 4)}` : `Mois ${body.dateReference.slice(0, 7)}`
      const pct = (v: number | null | undefined) => v === null || v === undefined ? '—' : `${String(v).replace('.', ',')} %`
      // Objectifs O1 : pas d'objectif individuel. Vue collaborateur = contributions aux zones (si la RPC les fournit).
      const contributionsView = !parZone && data.lignes.some(l => Array.isArray(l.contributions))
      // Retours RI : colonne État (collaborateurs) si la RPC la fournit ; plus d'État pour les zones (lot R3),
      // une zone inactive est signalée dans son libellé.
      const avecEtat = !parZone && data.lignes.some(l => typeof l.actif === 'boolean')
      const etat = (v: boolean | null | undefined) => v === true ? 'Actif' : v === false ? 'Inactif' : ''
      const colEtat = avecEtat ? [{ key: 'etat', label: 'État' }] : []
      let section: Section
      if (contributionsView) {
        const rows: ReportRow[] = []
        for (const l of data.lignes) {
          const nom = `${l.prenom} ${l.nom}`.trim()
          const contributions = l.contributions || []
          if (!contributions.length) rows.push({ collaborateur: nom, etat: etat(l.actif), agence: l.agence_nom || '', zone: 'Aucune fiche en zone', realise: l.realise, part: null, realise_zone: null, objectif_zone: null, taux_zone: null })
          for (const c of contributions) rows.push({ collaborateur: nom, etat: etat(l.actif), agence: l.agence_nom || '', zone: `${c.zone_nom} #${c.zone_numero ?? ''}`.trim(), realise: c.realise, part: pct(c.part), realise_zone: c.realise_zone, objectif_zone: c.objectif_zone, taux_zone: c.taux_zone })
        }
        section = { title: 'Contribution des collaborateurs aux zones', columns: [
          { key: 'collaborateur', label: 'Collaborateur' }, ...colEtat, { key: 'agence', label: 'Agence' }, { key: 'zone', label: 'Zone' },
          { key: 'realise', label: 'Réalisé du collaborateur', money }, { key: 'part', label: 'Part dans la zone' },
          { key: 'realise_zone', label: 'Réalisé de la zone', money }, { key: 'objectif_zone', label: 'Objectif de la zone', money }, { key: 'taux_zone', label: 'Taux zone (%)' },
        ], rows }
      } else {
        const rows = data.lignes.map(l => ({
          zone: parZone ? (l.zone_id ? `${l.zone_nom} #${l.zone_numero}${l.zone_actif === false ? ' (inactive)' : ''}` : 'Sans zone') : (l.zones || []).join(', '),
          agence: l.agence_nom || '',
          etat: etat(l.actif),
          collaborateur: parZone
            ? (l.intervenants ? l.intervenants.map(i => `${i.prenom} ${i.nom} (${pct(i.part)})`).join(', ') : (l.collaborateurs || []).join(', '))
            : `${l.prenom} ${l.nom}`.trim(),
          objectif: l.objectif, realise: l.realise, taux: l.taux, ecart: l.ecart, autres_ecarts: l.autres_ecarts, nb_regularisations: l.nb_regularisations,
        }))
        rows.push({ zone: '', agence: '', etat: '', collaborateur: 'TOTAL', objectif: data.total.objectif, realise: data.total.realise, taux: data.total.taux, ecart: data.total.ecart, autres_ecarts: null as unknown as number, nb_regularisations: null as unknown as number })
        const withIntervenants = parZone && data.lignes.some(l => Array.isArray(l.intervenants))
        section = { title: parZone ? 'Réalisation par zone' : 'Réalisation par collaborateur', columns: [
          { key: 'zone', label: 'Zone' }, { key: 'agence', label: 'Agence' }, ...colEtat, { key: 'collaborateur', label: parZone ? (withIntervenants ? 'Intervenants (part du réalisé)' : 'Collaborateurs affectés') : 'Collaborateur' },
          { key: 'objectif', label: 'Objectif', money }, { key: 'realise', label: 'Réalisé', money }, { key: 'taux', label: 'Taux (%)' },
          { key: 'ecart', label: 'Écart', money }, { key: 'autres_ecarts', label: 'Autres écarts', money: true }, { key: 'nb_regularisations', label: 'Régul.' },
        ], rows }
      }
      model = {
        title: 'Tableau de bord des objectifs — ' + label,
        agent: 'Pilotage des objectifs par zone',
        period: perLabel,
        status: 'OFFICIEL — fiches validées',
        generated: new Date().toLocaleString('fr-FR', { timeZone: 'Africa/Lome' }),
        scope: [{ label: 'Indicateur', value: label }, { label: 'Vue', value: parZone ? 'Par zone (zone figée à la saisie)' : 'Par collaborateur' }, { label: 'Période', value: perLabel }, { label: 'Objectifs', value: 'Objectif en vigueur sur la période' }, { label: 'Comptes bloqués', value: body.inclureBloques === false ? 'Exclus' : 'Inclus' }, { label: 'Données', value: 'Fiches validées' }],
        sections: [section],
      }
      suffix = body.periodicite === 'journalier' ? body.dateReference : body.periodicite === 'annuel' ? body.dateReference.slice(0, 4) : body.dateReference.slice(0, 7)
    } else {
      const p = body.type === 'objectifs_consolides' ? objectivePeriod(body.periodicite, body.dateReference) : body.periode
      if (!p || !validPeriod(p) || (Date.parse(p.fin) - Date.parse(p.debut)) / 86400000 >= 366) return fail('Choisissez une période valide de 366 jours maximum.', 400)
      if (!Array.isArray(body.statuts) || !body.statuts.length || body.statuts.length > 3 || !body.statuts.every((s: unknown) => typeof s === 'string' && STATUTS.includes(s as Statut))) return fail('Statuts invalides.', 400)
      if (body.type === 'objectifs_consolides') {
        if (!validObjectiveSelection(body.mesure, body.comptes, body.agenceId) || !validObjectiveReport(body.niveau, body.periodicite, body.dateReference, body.agenceId, body.comptes)) return fail('Filtres des objectifs invalides.', 400)
        if (body.niveau === 'global' && agent.role === 'responsable') return fail('Vue société réservée à la direction.', 403)
        const result = await client.rpc('rapport_objectifs_periode', consolidatedArgs(body.mesure, body.comptes, body.agenceId, body.niveau, body.periodicite, body.dateReference, [...new Set<Statut>(body.statuts)]))
        model = consolidatedModel(assertRpc<ConsolidatedReport>(result.data, result.error))
      } else if (body.type === 'reseau') {
        if (!validNetworkFilters(body.filtres)) return fail('Périmètre réseau invalide.', 400)
        const result = await client.rpc('rapport_reseau', { p_date_debut: p.debut, p_date_fin: p.fin, p_statuts: [...new Set(body.statuts)], ...networkArgs(body.filtres) })
        const report = assertRpc<NetworkReport>(result.data, result.error)
        // Names are resolved with the same authenticated client, never accepted from the body.
        // The report can legitimately have no activity for an existing selected target.
        const names: NetworkNames = {}
        const lookups = [
          ['agence','agences','nom',body.filtres.agenceId],
          ['equipe','equipes','nom',body.filtres.equipeId],
          ['membre','agents','prenom,nom',body.filtres.membreId],
        ] as const
        await Promise.all(lookups.map(async ([kind,table,fields,id]) => {
          if (!id || id === NO_ATTACHMENT) return
          const lookup = await client.from(table).select(fields).eq('id',id).maybeSingle()
          if (lookup.error) throw new Error('Périmètre indisponible.')
          const row = lookup.data as { nom?: string; prenom?: string } | null
          if (row?.nom) names[kind] = kind === 'membre' ? [row.prenom,row.nom].filter(Boolean).join(' ') : row.nom
        }))
        model = selectNetworkSections(networkModel(report,names),body.sections)
      } else if (body.type === 'agence') {
        if (['dg', 'admin'].includes(agent.role) && (typeof body.agenceId !== 'string' || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(body.agenceId))) return fail('Agence requise.', 400)
        // Agency is derived by the RPC from the authenticated RA, never from the body.
        const result = await client.rpc('rapport_agence', { ...(['dg', 'admin'].includes(agent.role) ? { p_agence_id: body.agenceId } : {}), p_date_debut: p.debut, p_date_fin: p.fin, p_statuts: [...new Set(body.statuts)] })
        model = selectAgencySections(agencyModel(assertRpc<AgencyReport>(result.data, result.error)), body.sections)
      } else if (body.type === 'equipe') {
        if (typeof body.inclureChef !== 'boolean') return fail('Périmètre équipe invalide.', 400)
        if (['responsable', 'dg', 'admin'].includes(agent.role) && (typeof body.equipeId !== 'string' || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(body.equipeId))) return fail('Équipe requise.', 400)
        const result = await client.rpc('rapport_equipe', { ...(['responsable', 'dg', 'admin'].includes(agent.role) ? { p_equipe_id: body.equipeId } : {}), p_date_debut: p.debut, p_date_fin: p.fin, p_statuts: [...new Set(body.statuts)], p_inclure_chef: body.inclureChef })
        model = teamModel(assertRpc<TeamReport>(result.data, result.error))
      } else {
        const args = { p_agent_id: target, p_date_debut: p.debut, p_date_fin: p.fin }
        const filtered = { ...args, p_statuts: [...new Set(body.statuts)] }
        const result = await client.rpc('rapport_intervalle', filtered)
        const report = assertRpc<IntervalReport>(result.data, result.error)
        checkReport(report)
        if (body.type === 'statistiques') {
          const [c, r, o] = await Promise.all([client.rpc('agent_comparaison', filtered), client.rpc('agent_regularite', args), client.rpc('agent_objectifs_avec_progression', { p_agent_id: target, p_date: todayLome() })])
          const comparison = assertRpc<Comparison>(c.data, c.error)
          for (const [metric] of METRICS) if (Number(comparison.actuel[metric]) !== Number(report.totaux[metric])) throw new Error('Les données ont changé. Actualisez avant de réexporter.')
          model = intervalModel(report, { comparison, regularity: assertRpc<Regularity>(r.data, r.error), objectives: assertRpc<Objectives>(o.data, o.error) })
        } else model = intervalModel(report)
      }
      suffix = `${p.debut}_${p.fin}`
    }
    const buffer = body.format === 'pdf' ? await renderAgentPdf(model) : await renderAgentExcel(model)
    return new Response(new Uint8Array(buffer), { headers: { ...headers, 'Content-Type': body.format === 'pdf' ? 'application/pdf' : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', 'Content-Disposition': `attachment; filename="percom-${body.type}-${suffix}.${body.format}"` } })
  } catch {
    // Never forward internal SQL errors or return a partial report as a successful file.
    return fail('Export impossible : accès refusé, données modifiées ou service indisponible. Actualisez puis réessayez.', 422)
  }
}
