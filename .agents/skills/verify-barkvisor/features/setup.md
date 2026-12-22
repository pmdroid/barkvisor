# Setup wizard (first run)

## Sub-features

- **Welcome** — Device name field (prefilled from hostname) + checkbox **Private single-user machine — skip sign-in on this computer** + **Continue**. Joining an existing Home is CLI-only: `barkvisor join --code`
- Create path: **Add a passkey** (localhost or https hostname, not a raw IP) → **Image Library** folder pick → **Image Catalog** sync (or Skip) → **All Set!** → **Launch Dashboard**
- **Enter your setup code** (another computer) or **Sign in to finish setup** (a passkey exists already) comes before the wizard. The Device's own browser sees neither before the first passkey.
- At a plain address (`http://<ip>:7777`) the passkey step shows **With Tailscale / With my own domain / With a tunnel from this computer / Decide later** instead. **Decide later** → **Continue without a passkey** finishes setup; the Dashboard then shows an **Add a passkey** reminder that opens the same choices in Settings.
- Ops-checklist rail tracks 01–05; setup is forced until `/api/setup/status` says `complete`. `/api/setup/complete` rejects until an admin exists and a Library folder is saved.

## How to get to it (user POV)

Open `http://<device>:7777` on an unprovisioned Device — the router redirects everything to `/setup`. It only exists before first-run; a provisioned instance redirects `/setup` to login.

To join an existing Home on a fresh Device, do not use the web wizard — run:

```sh
barkvisor join --code 'barkvisor://pair/v1?…'
```

## Driving it with Playwright

Start an unprovisioned instance, then run the committed flow driver:

```sh
scripts/dev-instance.sh start --name setup-verify --no-provision
bun helpers/setup-flow.mjs --base "$URL" --dir evidence/run-setup
```

`setup-flow.mjs` walks the real user path (welcome → passkey via Chromium virtual authenticator → **Save folder** on the prefilled Library path → catalog skip → launch). Browse is optional; Continue stays disabled until save. Screenshots go into `--dir`. Exit nonzero unless `/api/setup/status` reports `complete:true`. Use `http://localhost`, not `127.0.0.1`. First finish lands on `/dashboard` with the JWT from `POST /api/setup/complete` — no login screen. If the instance already has a passkey, a new browser has to sign in first: pass `--code` with a code from `barkvisor sign-in-code` (run it with the instance's `BARKVISOR_DATA_DIR`) and the helper resumes at Library. `--code` also covers a remote `--base`, where setup starts with **Enter your setup code**.

`--join-payload` is not a helper flag. Pairing proof is `scripts/dev-instance.sh pair`, not this wizard.

## Gotchas

- The daemon serves a **bundled** SPA — after changing `frontend/src`, rebuild (`bunx vite build` in `frontend/`) and restart the instance with `BARKVISOR_FRONTEND_DIR=$PWD/frontend/dist` or you will verify stale UI.
- Catalog sync performs a real network fetch; the driver clicks **Skip** to stay hermetic.
- Pairing two Devices for end-to-end proof uses `scripts/dev-instance.sh pair <home> <joiner>` (joiner must be `--no-provision`), not the setup UI.
