import { createClient } from '@supabase/supabase-js'
import ExcelJS from 'exceljs'

export const runtime = 'nodejs'
export const dynamic = 'force-dynamic'

// Import des objectifs de zone depuis le classeur « OBJECTIF AGENTS COMM ».
// Mappe chaque ligne Agence + « Zone N » → la zone PERCOM (nom d'agence + numero),
// agrège les cibles par zone, puis crée l'objectif mensuel via objectifs_zone_definir.
// dryRun=true : aperçu sans écriture.

type Row = Record<string, number>
const norm = (s: unknown) => String(s ?? '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/\s+/g, ' ').trim()
const num = (v: unknown): number => {
  if (v === null || v === undefined) return 0
  if (typeof v === 'number') return v
  if (typeof v === 'object' && v !== null && 'result' in v) return num((v as { result: unknown }).result)
  const n = Number(String(v).replace(/[^\d.-]/g, ''))
  return Number.isFinite(n) ? n : 0
}
function cellText(v: unknown): string {
  if (v && typeof v === 'object') {
    if ('result' in v) return cellText((v as { result: unknown }).result)
    if ('text' in v) return String((v as { text: unknown }).text)
    if ('richText' in v) return (v as { richText: { text: string }[] }).richText.map(t => t.text).join('')
  }
  return v === null || v === undefined ? '' : String(v)
}

export async function POST(request: Request) {
  try {
    const body = await request.json().catch(() => null)
    const token = typeof body?.callerToken === 'string' ? body.callerToken : request.headers.get('Authorization')?.match(/^Bearer (.+)$/)?.[1]
    if (!token) return Response.json({ ok: false, error: 'Session requise.' }, { status: 401 })
    if (typeof body?.fileBase64 !== 'string') return Response.json({ ok: false, error: 'Fichier manquant.' }, { status: 400 })
    const debut = typeof body.debut === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(body.debut) ? body.debut : ''
    const fin = typeof body.fin === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(body.fin) ? body.fin : ''
    if (!debut || !fin || debut > fin) return Response.json({ ok: false, error: 'Période de validité invalide.' }, { status: 400 })
    const dryRun = body.dryRun !== false

    const url = process.env.NEXT_PUBLIC_SUPABASE_URL, key = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
    if (!url || !key) return Response.json({ ok: false, error: 'Configuration serveur indisponible.' }, { status: 503 })
    const client = createClient(url, key, { global: { headers: { Authorization: `Bearer ${token}` } }, auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } })
    const { data: auth } = await client.auth.getUser(token)
    if (!auth?.user) return Response.json({ ok: false, error: 'Session expirée.' }, { status: 401 })
    const { data: me } = await client.from('agents').select('role, actif, statut').eq('user_id', auth.user.id).single()
    if (!me || me.role !== 'admin' || me.actif !== true || me.statut !== 'actif') return Response.json({ ok: false, error: 'Accès réservé à un administrateur actif.' }, { status: 403 })

    // Référentiels (sous le JWT) : agences + zones.
    const { data: agences, error: ae } = await client.from('agences').select('id, nom')
    const { data: zones, error: ze } = await client.from('zones').select('id, numero, agence_id')
    if (ae || ze || !agences || !zones) return Response.json({ ok: false, error: 'Référentiels indisponibles.' }, { status: 503 })
    const agencyByName = new Map(agences.map(a => [norm(a.nom), a.id]))
    // Correspondances nom Excel → nom PERCOM lorsque l'intitulé diffère.
    const aliases: Record<string, string> = { prestige: 'prestige - zorobar', dzagble: 'djagble', madjikpeto: 'agoe-madjikpeto' }
    const resolveAgency = (name: string) => agencyByName.get(norm(name)) ?? agencyByName.get(aliases[norm(name)] ?? '')
    const zoneByKey = new Map(zones.map(z => [`${z.agence_id}#${z.numero}`, z.id]))

    // Parse du classeur.
    const buffer = Buffer.from(body.fileBase64, 'base64')
    const wb = new ExcelJS.Workbook()
    try { await wb.xlsx.load(buffer as unknown as ArrayBuffer) } catch { return Response.json({ ok: false, error: 'Fichier Excel illisible.' }, { status: 400 }) }
    const ws = wb.worksheets[0]
    if (!ws) return Response.json({ ok: false, error: 'Feuille introuvable.' }, { status: 400 })

    // Repérage de la ligne d'en-tête + des colonnes par libellé.
    const map = { collecte: 'cible_montant_smart', commission: 'cible_commissions', 'adhesion tontine': 'cible_adhesions', reactivation: 'cible_reactivations_nb', 'ouverture de compte': 'cible_comptes_dat', 'plan epargne': 'cible_depot_pe' } as const
    let headerRow = -1, colAgence = -1, colZone = -1
    const colTarget: Record<number, string> = {}, colAssurance: number[] = []
    for (let r = 1; r <= Math.min(ws.rowCount, 15) && headerRow < 0; r++) {
      const row = ws.getRow(r)
      for (let c = 1; c <= ws.columnCount; c++) {
        const h = norm(cellText(row.getCell(c).value))
        if (h === 'collecte') headerRow = r
      }
      if (headerRow === r) {
        for (let c = 1; c <= ws.columnCount; c++) {
          const h = norm(cellText(row.getCell(c).value))
          if (h.includes('agence') || h.includes('guichet')) colAgence = c
          else if (h === 'zone') colZone = c
          else if (h in map) colTarget[c] = map[h as keyof typeof map]
          else if (h.includes('assurance')) colAssurance.push(c)
        }
      }
    }
    if (headerRow < 0 || colAgence < 0 || colZone < 0) return Response.json({ ok: false, error: 'En-tête non reconnu (colonnes Agence/Zone/Collecte attendues).' }, { status: 400 })

    // Agrégation par zone.
    const perZone = new Map<string, Row>()
    const unmatched: { agence: string; zone: string; motif: string }[] = []
    for (let r = headerRow + 1; r <= ws.rowCount; r++) {
      const row = ws.getRow(r)
      const agenceTxt = cellText(row.getCell(colAgence).value).trim()
      const zoneTxt = cellText(row.getCell(colZone).value).trim()
      if (!agenceTxt || /^total/i.test(agenceTxt) || !zoneTxt) continue
      const agenceId = resolveAgency(agenceTxt)
      const numero = Number(zoneTxt.match(/\d+/)?.[0])
      if (!agenceId) { unmatched.push({ agence: agenceTxt, zone: zoneTxt, motif: 'Agence inconnue' }); continue }
      if (!Number.isInteger(numero)) { unmatched.push({ agence: agenceTxt, zone: zoneTxt, motif: 'Numéro de zone illisible' }); continue }
      const zoneId = zoneByKey.get(`${agenceId}#${numero}`)
      if (!zoneId) { unmatched.push({ agence: agenceTxt, zone: zoneTxt, motif: `Zone ${numero} absente de l’agence` }); continue }
      const acc: Row = perZone.get(zoneId) || { cible_montant_smart: 0, cible_commissions: 0, cible_adhesions: 0, cible_reactivations_nb: 0, cible_comptes_dat: 0, cible_depot_pe: 0, cible_assurances_nb: 0 }
      for (const [c, champ] of Object.entries(colTarget)) acc[champ] += num(row.getCell(Number(c)).value)
      for (const c of colAssurance) acc.cible_assurances_nb += num(row.getCell(c).value)
      perZone.set(zoneId, acc)
    }

    const zoneName = new Map(zones.map(z => [z.id, { numero: z.numero, agence: agences.find(a => a.id === z.agence_id)?.nom || '' }]))
    const matched = [...perZone.entries()].map(([zoneId, cibles]) => ({ zoneId, agence: zoneName.get(zoneId)?.agence, numero: zoneName.get(zoneId)?.numero, cibles }))

    if (dryRun) return Response.json({ ok: true, dryRun: true, a_creer: matched.length, non_mappes: unmatched.length, matched: matched.slice(0, 200), unmatched: unmatched.slice(0, 200) })

    let cree = 0, ignore = 0
    const erreurs: { agence?: string; numero?: number; erreur: string }[] = []
    for (const m of matched) {
      const r = await client.rpc('objectifs_zone_definir', { p_zone_id: m.zoneId, p_date_debut: debut, p_date_fin: fin, p_cibles: m.cibles, p_titre: `Import ${debut.slice(0, 4)}`, p_id: null })
      const data = r.data as { ok?: boolean; code?: string; erreur?: string } | null
      if (r.error || !data?.ok) {
        if (data?.code === 'chevauchement') ignore++
        else erreurs.push({ agence: m.agence, numero: m.numero, erreur: data?.erreur || r.error?.message || 'Échec' })
      } else cree++
    }
    return Response.json({ ok: true, dryRun: false, cree, ignore, erreurs: erreurs.slice(0, 100), non_mappes: unmatched.length })
  } catch {
    return Response.json({ ok: false, error: 'Import impossible. Vérifiez le fichier et réessayez.' }, { status: 500 })
  }
}
