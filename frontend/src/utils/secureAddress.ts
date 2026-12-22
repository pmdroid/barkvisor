import { isIPHostname } from './webauthn'

/** Where another computer must land after it moves to the secure address. */
export type MovePath = '/setup' | '/login'

export type AddressCheck = 'same' | 'other' | 'unreachable'

export function isLoopbackHostname(hostname: string): boolean {
  const name = hostname.replace(/^\[|\]$/g, '')
  return name === 'localhost' || name === '::1' || /^127\./.test(name)
}

/** Turns what someone typed into an origin, or says in plain words why it can't work. */
export function parseSecureAddress(raw: string): { origin: string } | { problem: string } {
  const typed = raw.trim()
  if (!typed) return { problem: 'Enter the address, like bark.example.com.' }
  if (/^http:/i.test(typed)) return { problem: 'Passkeys need an address that starts with https://.' }
  let url: URL
  try {
    url = new URL(/^[a-z][a-z0-9+.-]*:\/\//i.test(typed) ? typed : `https://${typed}`)
  } catch {
    return { problem: 'That is not a web address. It should look like bark.example.com.' }
  }
  if (url.protocol !== 'https:') return { problem: 'Passkeys need an address that starts with https://.' }
  if (isIPHostname(url.hostname.replace(/^\[|\]$/g, ''))) {
    return { problem: 'Passkeys need a name. A number like 192.168.1.10 does not work.' }
  }
  if (isLoopbackHostname(url.hostname)) {
    return { problem: 'localhost opens only on the computer you type it on. Enter a domain.' }
  }
  return { origin: url.origin }
}

/**
 * Asks the address who it is, from this browser, because only this browser shows whether
 * this computer can open it. No session goes along: the address may belong to someone else.
 */
export async function checkSecureAddress(
  origin: string,
  instance: string,
  fetcher: typeof fetch = fetch,
  timeoutMs = 8000,
): Promise<AddressCheck> {
  try {
    const res = await fetcher(`${origin}/api/setup/status`, {
      credentials: 'omit',
      cache: 'no-store',
      signal: AbortSignal.timeout(timeoutMs),
    })
    const body: unknown = await res.json()
    const answered = (body as { instance?: unknown } | null)?.instance
    return typeof answered === 'string' && answered === instance ? 'same' : 'other'
  } catch {
    return 'unreachable'
  }
}

/** The code goes after the #, which browsers keep out of requests and server logs. */
export function moveUrl(origin: string, path: MovePath, code: string): string {
  return `${origin}${path}#code=${encodeURIComponent(code)}`
}

/** Reads the code from the address once and removes it, so it stays out of the history. */
export function takeMoveCode(
  location: Pick<Location, 'hash' | 'pathname' | 'search'>,
  history: Pick<History, 'replaceState' | 'state'>,
): string | null {
  const code = new URLSearchParams(location.hash.replace(/^#/, '')).get('code')
  if (!code) return null
  history.replaceState(history.state, '', `${location.pathname}${location.search}`)
  return code
}

/** Makes the Device's page appear at localhost on the computer that runs it. */
export function tunnelCommand(hostname: string, port: number): string {
  return `ssh -L ${port}:localhost:${port} <user>@${hostname.replace(/^\[|\]$/g, '')}`
}
