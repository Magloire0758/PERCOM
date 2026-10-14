const fs = require('node:fs')
const Module = require('node:module')
const assert = require('node:assert/strict')
const ts = require('typescript')

require.extensions['.ts'] = (module, filename) => module._compile(
  ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2020 },
  }).outputText,
  filename,
)

let authenticated = true
let callerAgent = { id: 'admin-profile', role: 'admin', statut: 'actif', actif: true, archive_at: null }
let prepare = { ok: true, agent_id: 'target-profile', user_id: 'target-auth' }
let authMissing = false
let deleteFails = false
const deletes = []
const finalizations = []

const originalLoad = Module._load
Module._load = function (name, parent, isMain) {
  if (name === '@supabase/supabase-js') {
    return {
      createClient: (_url, key) => {
        if (key === 'anon') {
          return { rpc: async () => ({ data: prepare, error: null }) }
        }
        return {
          auth: {
            getUser: async () => ({ data: { user: authenticated ? { id: 'admin-auth' } : null }, error: authenticated ? null : { message: 'invalid' } }),
            admin: {
              getUserById: async () => authMissing
                ? { data: { user: null }, error: { status: 404, code: 'user_not_found' } }
                : { data: { user: { id: 'target-auth', deleted_at: null } }, error: null },
              deleteUser: async (id, soft) => {
                deletes.push({ id, soft })
                return { data: {}, error: deleteFails ? { message: 'failed' } : null }
              },
            },
          },
          from: () => {
            const query = { select: () => query, eq: () => query, single: async () => ({ data: callerAgent, error: null }) }
            return query
          },
          rpc: async (_name, args) => {
            finalizations.push(args)
            return { data: { ok: true }, error: null }
          },
        }
      },
    }
  }
  return originalLoad.call(this, name, parent, isMain)
}

process.env.NEXT_PUBLIC_SUPABASE_URL = 'https://example.invalid'
process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = 'anon'
process.env.SUPABASE_SERVICE_ROLE_KEY = 'service'

const { POST } = require('../app/api/admin/archive-user/route.ts')
const request = (extra = {}) => new Request('http://localhost/api/admin/archive-user', {
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ agentId: 'target-profile', motif: 'Départ confirmé', callerToken: 'token', ...extra }),
})

async function main() {
  authenticated = false
  assert.equal((await POST(request())).status, 401)
  authenticated = true

  callerAgent = { ...callerAgent, actif: false }
  assert.equal((await POST(request())).status, 403)
  callerAgent = { ...callerAgent, actif: true }

  assert.equal((await POST(request({ agentId: 'admin-profile' }))).status, 403)
  assert.equal((await POST(request({ motif: 'x' }))).status, 400)

  prepare = { ok: false, erreur: 'Dernier administrateur.' }
  assert.equal((await POST(request())).status, 400)

  prepare = { ok: true, agent_id: 'target-profile', user_id: 'target-auth' }
  assert.equal((await POST(request())).status, 200)
  assert.deepEqual(deletes.at(-1), { id: 'target-auth', soft: true })
  assert.equal(finalizations.at(-1).p_succes, true)

  deleteFails = true
  assert.equal((await POST(request())).status, 502)
  assert.equal(finalizations.at(-1).p_succes, false)
  deleteFails = false

  authMissing = true
  assert.equal((await POST(request())).status, 200)
  assert.equal(finalizations.at(-1).p_succes, true)
  authMissing = false

  prepare = { ok: true, agent_id: 'target-profile', user_id: 'target-auth', deja_archive: true }
  const before = deletes.length
  assert.equal((await POST(request())).status, 200)
  assert.equal(deletes.length, before)

  console.log('PASS archive-user: admin actif, auto-protection, soft delete, reprise et finalisation serveur.')
}

main().catch(error => {
  console.error(error)
  process.exitCode = 1
})
