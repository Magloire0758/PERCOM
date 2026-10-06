import { createBrowserClient } from '@supabase/ssr'
import type { AuthError, User } from '@supabase/supabase-js'

export const supabase = createBrowserClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
)

const projectRef = (() => {
  try {
    return new URL(process.env.NEXT_PUBLIC_SUPABASE_URL || '').hostname.split('.')[0]
  } catch {
    return ''
  }
})()

const authStorageKey = projectRef ? `sb-${projectRef}-auth-token` : ''
const invalidSessionCodes = new Set([
  'refresh_token_not_found',
  'refresh_token_already_used',
  'session_not_found',
  'session_expired',
])

function isInvalidSessionError(error: AuthError | null) {
  if (!error) return false
  const code = 'code' in error ? error.code : undefined
  const message = error.message.toLowerCase()
  return (
    (typeof code === 'string' && invalidSessionCodes.has(code)) ||
    message.includes('invalid refresh token') ||
    message.includes('refresh token not found') ||
    message.includes('auth session missing')
  )
}

function clearBrowserAuthArtifacts() {
  if (typeof window === 'undefined' || !authStorageKey) return

  for (const storageName of ['localStorage', 'sessionStorage'] as const) {
    try {
      const storage = window[storageName]
      for (let index = storage.length - 1; index >= 0; index -= 1) {
        const key = storage.key(index)
        if (key && (key === authStorageKey || key.startsWith(`${authStorageKey}-`))) {
          storage.removeItem(key)
        }
      }
    } catch {
      // Le nettoyage des cookies ci-dessous reste disponible si le stockage est bloqué.
    }
  }

  try {
    for (const cookie of document.cookie.split(';')) {
      const name = cookie.split('=')[0]?.trim()
      if (name && (name === authStorageKey || name.startsWith(`${authStorageKey}.`) || name.startsWith(`${authStorageKey}-`))) {
        document.cookie = `${name}=; Path=/; Max-Age=0; SameSite=Lax`
      }
    }
  } catch {
    // Une politique navigateur restrictive ne doit pas empêcher la redirection.
  }
}

export async function getCurrentUserSafely(): Promise<{ user: User | null; error: AuthError | null }> {
  const { data, error } = await supabase.auth.getUser()
  if (isInvalidSessionError(error)) clearBrowserAuthArtifacts()
  return { user: data.user, error }
}

export async function getAccessTokenSafely(): Promise<string | null> {
  const { data, error } = await supabase.auth.getSession()
  if (isInvalidSessionError(error)) {
    clearBrowserAuthArtifacts()
    return null
  }
  if (!data.session) clearBrowserAuthArtifacts()
  return data.session?.access_token ?? null
}

export async function signOutAndClear() {
  try {
    await supabase.auth.signOut()
  } catch {
    // Le nettoyage local reste obligatoire même si la session serveur est déjà invalide.
  } finally {
    clearBrowserAuthArtifacts()
  }
}

export function redirectToLogin() {
  if (typeof window !== 'undefined') window.location.replace('/login')
}
