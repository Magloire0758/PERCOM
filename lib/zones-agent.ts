import { supabase } from '@/lib/supabase'

export interface ZoneOption { id: string; label: string }

type ZoneJointe = {
  id: string
  numero: number | string | null
  nom: string | null
  agences?: { nom?: string | null } | { nom?: string | null }[] | null
}

type ZoneRpc = { id: string; numero: number | string | null; nom: string | null; agence: string | null }

function libelle(numero: number | string | null | undefined, nom: string | null | undefined, agence: string | null | undefined) {
  return [numero != null ? `Zone ${numero}` : null, nom, agence ? `(${agence})` : null].filter(Boolean).join(' · ') || 'Zone'
}

const trier = (zones: ZoneOption[]) => zones.sort((a, b) => a.label.localeCompare(b.label, 'fr', { numeric: true }))

/**
 * Zones affectées à un collaborateur (sans argument : l'utilisateur connecté ; admin : tout agent).
 * Passe par la RPC zones_pour_fiche (SECURITY DEFINER, indépendante de la RLS de zones/agences) ;
 * repli sur la lecture directe tant que la RPC n'est pas déployée.
 */
export async function chargerZonesAgent(agentId?: string | null): Promise<ZoneOption[]> {
  const rpc = await supabase.rpc('zones_pour_fiche', agentId ? { p_agent_id: agentId } : {})
  if (!rpc.error && rpc.data?.ok) {
    return trier(((rpc.data.zones || []) as ZoneRpc[]).map(z => ({ id: z.id, label: libelle(z.numero, z.nom, z.agence) })))
  }
  if (!agentId) return []
  const { data } = await supabase.from('agent_zones')
    .select('zone_id, zones(id, numero, nom, agences(nom))').eq('agent_id', agentId)
  return trier(((data || []) as { zone_id: string; zones: ZoneJointe | ZoneJointe[] | null }[]).map(row => {
    // Zone illisible (RLS) : on garde l'affectation, avec un libellé générique.
    const z = Array.isArray(row.zones) ? row.zones[0] : row.zones
    const agence = z ? (Array.isArray(z.agences) ? z.agences[0]?.nom : z.agences?.nom) : null
    return { id: row.zone_id, label: z ? libelle(z.numero, z.nom, agence) : 'Zone affectée' }
  }))
}
