/** Prints the address and a one-time code on the Device. */
export const SIGN_IN_CODE_COMMAND = 'sudo barkvisor sign-in-code'

const CODE_LENGTH = 8

/** Upper case, with the dash the command prints, whatever way it was typed. */
export function formatSignInCode(raw: string): string {
  const clean = raw.toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, CODE_LENGTH)
  return clean.length > 4 ? `${clean.slice(0, 4)}-${clean.slice(4)}` : clean
}

export function isCompleteSignInCode(code: string): boolean {
  return code.replace('-', '').length === CODE_LENGTH
}
