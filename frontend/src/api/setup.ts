import axios from 'axios'
import type { LibrarySettings } from './types'
import { createPasskey } from '../utils/webauthn'

const setupApi = axios.create({ baseURL: '/api/setup' })

setupApi.interceptors.request.use((config) => {
  const token = localStorage.getItem('token')
  if (token) config.headers.Authorization = `Bearer ${token}`
  return config
})

export { setupApi }

/** What this browser needs before the next setup step: nothing, a one-time code, or a sign-in. */
export type SetupAccess = 'open' | 'code' | 'signin'

export interface SetupStatus {
  complete: boolean
  /** Shared identity landed after a pairing join (admin exists). Not receipt-only. */
  joined?: boolean
  admin?: boolean
  authDisabled?: boolean
  authMode?: string
  proxied?: boolean
  access?: SetupAccess
  /** Changes with every start of the server. Tells whether another address is this same one. */
  instance?: string
  /** The saved address where passkeys work. */
  secureUrl?: string | null
}

export interface InterfaceInfo {
  name: string
  displayName: string
  ipAddress: string
  bridgeStatus: string | null
}

export interface RepoSyncStatus {
  syncing: boolean
  message: string
  done: boolean
  error: string | null
  imageCount: number
  templateCount: number
  /** Something worth knowing about a sync that worked, in plain words. */
  note?: string | null
}

export async function getSetupStatus(): Promise<SetupStatus> {
  const { data } = await setupApi.get('/status')
  return data
}

/** Adds the first passkey and returns the session that the rest of setup needs. */
export async function registerSetupPasskey(name?: string): Promise<string> {
  const { data: begin } = await setupApi.post<{ sessionId: string; publicKey: Record<string, unknown> }>(
    '/passkeys/register/begin',
    name ? { name } : {},
  )
  const credential = await createPasskey(begin.publicKey)
  const { data } = await setupApi.post<{ token: string }>('/passkeys/register/finish', {
    sessionId: begin.sessionId,
    credential,
    name,
  })
  return data.token
}

export async function listInterfaces(): Promise<InterfaceInfo[]> {
  const { data } = await setupApi.get('/interfaces')
  return data
}

export async function installBridge(iface: string): Promise<{ success: boolean; message?: string }> {
  const { data } = await setupApi.post('/bridge', { interface: iface })
  return data
}

export async function skipBridge(): Promise<void> {
  await setupApi.post('/bridge/skip')
}

export async function startRepoSync(): Promise<RepoSyncStatus> {
  const { data } = await setupApi.post('/repositories/sync')
  return data
}

export async function getRepoSyncStatus(): Promise<RepoSyncStatus> {
  const { data } = await setupApi.get('/repositories/status')
  return data
}

/** Without a passkey, signing in takes a one-time code until one is added. */
export async function completeSetup(withoutPasskey = false): Promise<{ token: string }> {
  const { data } = await setupApi.post('/complete', withoutPasskey ? { withoutPasskey } : undefined)
  return data
}

export async function getSetupLibrary(): Promise<LibrarySettings> {
  const { data } = await setupApi.get<LibrarySettings>('/library')
  return data
}

export async function saveSetupLibrary(imageDirectory: string): Promise<LibrarySettings> {
  const { data } = await setupApi.put<LibrarySettings>('/library', { imageDirectory })
  return data
}
