import { supabase } from '@/lib/supabase'

export interface ZoneOption { id: string; label: string }

type ZoneJointe = {
  id: string
  numero: number | string | null
  nom: string | null
  agences?: { nom?: string | null } | { nom?: string | null }[] | null
}

/** Zones affectées à un collaborateur (agent : ses propres zones via la RLS ; admin : tout agent). */
export async function chargerZonesAgent(agentId: string): Promise<ZoneOption[]> {
  if (!agentId) return []
  const { data } = await supabase.from('agent_zones')
    .select('zone_id, zones(id, numero, nom, agences(nom))').eq('agent_id', agentId)
  return ((data || []) as { zone_id: string; zones: ZoneJointe | ZoneJointe[] | null }[]).flatMap(row => {
    const z = Array.isArray(row.zones) ? row.zones[0] : row.zones
    if (!z) return []
    const agence = Array.isArray(z.agences) ? z.agences[0]?.nom : z.agences?.nom
    const label = [z.numero != null ? `Zone ${z.numero}` : null, z.nom, agence ? `(${agence})` : null].filter(Boolean).join(' · ')
    return [{ id: z.id, label: label || 'Zone' }]
  }).sort((a, b) => a.label.localeCompare(b.label, 'fr'))
}
