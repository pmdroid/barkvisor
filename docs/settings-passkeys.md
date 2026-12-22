# Settings: Passkeys

The **Passkeys** tab stores WebAuthn credentials for this user. The web console signs in with a passkey only — no username or password.

Passkeys need a WebAuthn-capable browser in a secure context: **https** or **localhost**, and a hostname (MagicDNS or a DNS name). A raw IP is rejected, including `http://127.0.0.1`. Tailscale MagicDNS over **http** is not enough — terminate TLS (`tailscale serve --bg 7777`) and open `https://<magicdns>`. A passkey is bound to that hostname; one registered on localhost will not sign in on the tailnet name.

First-run setup registers the first passkey. Add more here.

If you open this tab at an address where passkeys do not work, it offers the same choices as setup: Tailscale, your own domain, or a tunnel. See [Choose a secure address](getting-started-first-launch.md#choose-a-secure-address).

## Add a passkey

1. Open **Settings → Passkeys** (`?tab=passkeys`).
2. Optionally name it, then click **Add passkey**.
3. Confirm with the platform prompt (Touch ID, Windows Hello, a password manager).

## Managing passkeys

- **Delete** asks for confirm. You cannot delete the last passkey. Already-issued sessions stay until they expire.

Sign in later with **Sign in with passkey** on the login page. The native Console also supports passkeys and phone sign-in offers. Password login remains available there for accounts provisioned with a password.

## Sign in without a passkey

When your passkey is out of reach, run this on the Device:

```sh
sudo barkvisor sign-in-code
```

It prints the Device's addresses and a one-time code that works for 10 minutes. On the login page, click **Use a one-time code instead** and enter it. At an address where passkeys do not work, the code field is already there. Then add a passkey for the address you use here in Settings. Each code works once, a new code replaces the last one, and the [Audit log](settings-audit-log.md) records when one is printed.

On Windows, leave out `sudo` and use a terminal opened as administrator.

If this session skips sign-in, the Passkeys tab is hidden. See [Settings → Security](settings-security.md).

## Related

- [Settings: API Keys](settings-api-keys.md)
- [Using the web UI](using-overview.md)
