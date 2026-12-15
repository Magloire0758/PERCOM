'use client'

import { useCallback, useEffect, useRef, useState } from 'react'
import { supabase } from './supabase'
import { assertRpc } from './agent-reporting'

type State<T> = { key: string; data: T | null; error: string; busy: boolean; refreshing: boolean }

// A changed query never displays the previous query's numbers. Late responses are ignored.
// A background refresh of the SAME query keeps the displayed numbers until the new ones arrive
// (no flicker): `busy` stays false, `refreshing` signals the reload, and a failed background
// refresh keeps the last good data.
export function useTeamRpc<T>(name: string, args: Record<string, unknown>, enabled = true) {
  const key = JSON.stringify({ name, args, enabled })
  const sequence = useRef(0)
  const [state, setState] = useState<State<T>>({ key: '', data: null, error: '', busy: true, refreshing: false })
  const refresh = useCallback(async () => {
    const id = ++sequence.current
    const query = JSON.parse(key)
    if (!query.enabled) return
    setState(prev => prev.key === key && prev.data !== null
      ? { ...prev, refreshing: true }
      : { key, data: null, error: '', busy: true, refreshing: false })
    try {
      const result = await supabase.rpc(query.name, query.args)
      const data = assertRpc<T>(result.data, result.error)
      if (id === sequence.current) setState({ key, data, error: '', busy: false, refreshing: false })
    } catch (e) {
      if (id !== sequence.current) return
      const message = e instanceof Error ? e.message : 'Lecture impossible.'
      setState(prev => prev.key === key && prev.data !== null
        ? { ...prev, refreshing: false }
        : { key, data: null, error: message, busy: false, refreshing: false })
    }
  }, [key])
  const cancel = useCallback(() => { sequence.current++ }, [])
  useEffect(() => {
    const initial = setTimeout(() => void refresh(), 0)
    // Bursts (focus + realtime events, several fiches saved at once) collapse into one reload.
    let pending: ReturnType<typeof setTimeout> | undefined
    const visible = () => {
      if (document.visibilityState !== 'visible') return
      clearTimeout(pending)
      pending = setTimeout(() => void refresh(), 800)
    }
    const timer = setInterval(visible, 60_000)
    window.addEventListener('focus', visible); window.addEventListener('online', visible)
    const channel = enabled ? supabase.channel(`team-${name}-${crypto.randomUUID()}`)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'fiches_journalieres' }, visible)
      .on('postgres_changes', { event: '*', schema: 'public', table: 'agents' }, visible).subscribe() : null
    return () => { cancel(); clearTimeout(initial); clearTimeout(pending); clearInterval(timer); window.removeEventListener('focus', visible); window.removeEventListener('online', visible); if (channel) void supabase.removeChannel(channel) }
  }, [cancel, enabled, name, refresh])
  // The query key is internal bookkeeping, never a React prop.
  const current = state.key === key && enabled
  return {
    data: current ? state.data : null,
    error: current ? state.error : '',
    busy: current ? state.busy : enabled,
    refreshing: current ? state.refreshing : false,
    refresh,
  }
}
