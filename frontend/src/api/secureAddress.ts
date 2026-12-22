import api from './client'
import { issueLoginOffer } from './loginOffer'
import { setupApi } from './setup'

/** Setup has its own calls, because nobody has an account yet. */
export type SecureAddressSource = 'setup' | 'system'

export interface SecureAddressStatus {
  secureUrl?: string | null
  port: number
  tailscale: {
    installed: boolean
    connected: boolean
    name?: string | null
    url?: string | null
  }
}

/** Exactly one is set. */
export interface TailscaleResult {
  url?: string | null
  approveUrl?: string | null
  command?: string | null
}

export async function getSecureAddress(source: SecureAddressSource): Promise<SecureAddressStatus> {
  const { data } = source === 'setup'
    ? await setupApi.get<SecureAddressStatus>('/secure-address')
    : await api.get<SecureAddressStatus>('/system/secure-address')
  return data
}

export async function turnOnTailscaleAddress(source: SecureAddressSource): Promise<TailscaleResult> {
  const { data } = source === 'setup'
    ? await setupApi.post<TailscaleResult>('/secure-address/tailscale')
    : await api.post<TailscaleResult>('/system/secure-address/tailscale')
  return data
}

/** A one-time code that carries this person over to the new address. */
export async function issueMoveCode(source: SecureAddressSource): Promise<string> {
  if (source === 'system') return (await issueLoginOffer()).code
  const { data } = await setupApi.post<{ code: string }>('/secure-address/code')
  return data.code
}
