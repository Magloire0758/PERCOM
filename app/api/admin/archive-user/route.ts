import { createClient } from '@supabase/supabase-js'
import { NextRequest, NextResponse } from 'next/server'

type RpcPayload = {
  ok?: boolean
  erreur?: string
  agent_id?: string
  user_id?: string
  deja_archive?: boolean
}

const jsonError = (message: string, status: number) =>
  NextResponse.json({ ok: false, error: message }, { status })

export async function POST(request: NextRequest) {
  try {
    const body = await request.json()
    const agentId = typeof body.agentId === 'string' ? body.agentId.trim() : ''
    const motif = typeof body.motif === 'string' ? body.motif.trim() : ''
    const callerToken = typeof body.callerToken === 'string' ? body.callerToken : ''

    if (!agentId || !callerToken || motif.length < 5) {
      return jsonError('Utilisateur, session et motif d’au moins 5 caractères requis.', 400)
    }

    const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL
    const anonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY
    const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY
    if (!supabaseUrl || !anonKey || !serviceKey) {
      return jsonError('Configuration serveur incomplète.', 500)
    }

    const admin = createClient(supabaseUrl, serviceKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    })

    const { data: caller, error: callerError } = await admin.auth.getUser(callerToken)
    if (callerError || !caller.user) return jsonError('Non authentifié.', 401)

    const { data: callerAgent, error: callerAgentError } = await admin
      .from('agents')
      .select('id,role,statut,actif,archive_at')
      .eq('user_id', caller.user.id)
      .single()
    if (
      callerAgentError ||
      callerAgent?.role !== 'admin' ||
      callerAgent.statut !== 'actif' ||
      callerAgent.actif !== true ||
      callerAgent.archive_at
    ) {
      return jsonError('Accès refusé (admin actif requis).', 403)
    }
    if (callerAgent.id === agentId) {
      return jsonError('Vous ne pouvez pas archiver votre propre compte.', 403)
    }

    // La préparation s’exécute avec la session humaine : l’audit conserve
    // ainsi l’administrateur réel, et non le compte technique service_role.
    const callerClient = createClient(supabaseUrl, anonKey, {
      global: { headers: { Authorization: `Bearer ${callerToken}` } },
      auth: { autoRefreshToken: false, persistSession: false },
    })
    const prepared = await callerClient.rpc('admin_preparer_archivage_agent', {
      p_agent_id: agentId,
      p_motif: motif,
    })
    if (prepared.error) return jsonError('Préparation de l’archivage impossible.', 400)

    const payload = (prepared.data || {}) as RpcPayload
    if (payload.ok !== true || !payload.user_id || !payload.agent_id) {
      return jsonError(payload.erreur || 'Archivage refusé.', 400)
    }
    if (payload.deja_archive) {
      return NextResponse.json({ ok: true, alreadyArchived: true })
    }

    let authErrorMessage = ''
    const existing = await admin.auth.admin.getUserById(payload.user_id)
    const missingAuthUser = Boolean(
      existing.error &&
        (existing.error.status === 404 || existing.error.code === 'user_not_found'),
    )

    if (existing.error && !missingAuthUser) {
      authErrorMessage = 'Vérification du compte Auth impossible.'
    } else if (!missingAuthUser && !existing.data.user?.deleted_at) {
      // true = soft delete. Le hard delete déclencherait la cascade SQL vers
      // public.agents et détruirait l’historique métier.
      const deleted = await admin.auth.admin.deleteUser(payload.user_id, true)
      if (deleted.error) authErrorMessage = 'Soft delete du compte Auth impossible.'
    }

    const finalized = await admin.rpc('admin_finaliser_archivage_agent', {
      p_agent_id: payload.agent_id,
      p_succes: !authErrorMessage,
      p_erreur: authErrorMessage || null,
    })
    const finalizedPayload = (finalized.data || {}) as RpcPayload
    if (finalized.error || finalizedPayload.ok !== true) {
      return jsonError(
        authErrorMessage
          ? 'Le profil est bloqué, mais la synchronisation Auth doit être reprise.'
          : 'Le compte Auth est archivé, mais la finalisation PERCOM doit être reprise.',
        500,
      )
    }
    if (authErrorMessage) {
      return jsonError(
        'Le profil est bloqué. L’archivage Auth a échoué et peut être relancé depuis cette fiche.',
        502,
      )
    }

    return NextResponse.json({ ok: true })
  } catch {
    return jsonError('Archivage du compte impossible.', 500)
  }
}
