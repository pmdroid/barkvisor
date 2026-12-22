import { describe, expect, test } from 'bun:test'
import {
  checkSecureAddress,
  isLoopbackHostname,
  moveUrl,
  parseSecureAddress,
  takeMoveCode,
  tunnelCommand,
} from './secureAddress'
import { passkeyBlock } from './webauthn'

describe('secure address', () => {
  test('accepts a domain however it is typed', () => {
    for (const typed of ['bark.example.com', ' https://bark.example.com/setup ', 'BARK.example.com']) {
      expect(parseSecureAddress(typed)).toEqual({ origin: 'https://bark.example.com' })
    }
    expect(parseSecureAddress('bark.example.com:8443')).toEqual({ origin: 'https://bark.example.com:8443' })
  })

  test('says why an address can not work', () => {
    for (const typed of ['', 'http://bark.example.com', '192.168.1.10', 'https://[::1]', 'localhost', 'a b', 'ftp://x.com']) {
      expect(parseSecureAddress(typed)).toHaveProperty('problem')
    }
  })

  test('tells this server from another one, and sends no session', async () => {
    const calls: { url: string; init?: RequestInit }[] = []
    const answering = (body: string) =>
      (async (url: string, init?: RequestInit) => {
        calls.push({ url, init })
        return new Response(body)
      }) as unknown as typeof fetch
    const origin = 'https://bark.example.com'
    expect(await checkSecureAddress(origin, 'one', answering('{"instance":"one"}'))).toBe('same')
    expect(await checkSecureAddress(origin, 'one', answering('{"instance":"two"}'))).toBe('other')
    expect(await checkSecureAddress(origin, '', answering('{}'))).toBe('other')
    expect(await checkSecureAddress(origin, 'one', answering('<html>'))).toBe('unreachable')
    const failing = (async () => {
      throw new TypeError('Failed to fetch')
    }) as unknown as typeof fetch
    expect(await checkSecureAddress(origin, 'one', failing)).toBe('unreachable')
    expect(calls[0]?.url).toBe('https://bark.example.com/api/setup/status')
    expect(calls[0]?.init?.credentials).toBe('omit')
    expect(calls[0]?.init?.headers).toBeUndefined()
  })

  test('carries the code after the # and removes it on arrival', () => {
    const url = new URL(moveUrl('https://bark.example.com', '/setup', 'ABCD-EFGH'))
    expect(url.search).toBe('')
    let shown = ''
    const history = {
      state: { position: 1 },
      replaceState: (_state: unknown, _title: string, next?: string | URL | null) => {
        shown = String(next)
      },
    }
    expect(takeMoveCode(url, history)).toBe('ABCD-EFGH')
    expect(shown).toBe('/setup')
    expect(takeMoveCode(new URL('https://bark.example.com/setup'), history)).toBeNull()
  })

  test('writes the tunnel command for this address', () => {
    expect(tunnelCommand('192.168.1.10', 7777)).toBe('ssh -L 7777:localhost:7777 <user>@192.168.1.10')
    expect(tunnelCommand('[fd00::5]', 7777)).toBe('ssh -L 7777:localhost:7777 <user>@fd00::5')
  })

  test('knows addresses that only the same computer opens', () => {
    for (const name of ['localhost', '127.0.0.1', '[::1]', '::1']) expect(isLoopbackHostname(name)).toBe(true)
    for (const name of ['192.168.1.10', 'bark.example.com']) expect(isLoopbackHostname(name)).toBe(false)
  })

  test('a browser without passkeys is not offered another address', () => {
    const cred = function PublicKeyCredential() {}
    const at = (hostname: string, isSecureContext: boolean, PublicKeyCredential?: unknown) =>
      passkeyBlock({ isSecureContext, PublicKeyCredential, location: { hostname } })?.kind
    expect(at('192.168.1.10', false, cred)).toBe('address')
    expect(at('studio.local', false, cred)).toBe('address')
    expect(at('bark.example.com', true)).toBe('browser')
  })
})
