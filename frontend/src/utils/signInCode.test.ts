import { describe, expect, test } from 'bun:test'
import { formatSignInCode, isCompleteSignInCode } from './signInCode'

describe('sign-in code', () => {
  test('reads the way the command prints it', () => {
    expect(formatSignInCode('abcdefgh')).toBe('ABCD-EFGH')
    expect(formatSignInCode(' ABCD-EFGH\n')).toBe('ABCD-EFGH')
    expect(formatSignInCode('abcd')).toBe('ABCD')
    expect(formatSignInCode('abcd-')).toBe('ABCD')
    expect(formatSignInCode('abcdefghjk')).toBe('ABCD-EFGH')
  })

  test('is complete at eight characters', () => {
    expect(isCompleteSignInCode('ABCD-EFGH')).toBe(true)
    expect(isCompleteSignInCode('ABCD-EFG')).toBe(false)
    expect(isCompleteSignInCode('')).toBe(false)
  })
})
