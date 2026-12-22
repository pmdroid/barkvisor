# First launch and setup

After installing a package, BarkVisor runs in the background and serves the web console on port `7777`.

Open `http://localhost:7777` in a browser on that Device. Use `localhost`, not `127.0.0.1`, because BarkVisor rejects raw IP addresses for passkeys.

If you want to add this Device to an existing Home, follow [Home and pairing](home-and-pairing.md) before creating a new Home.

See the [glossary](product-terminology.md) for Home, Device, and Workload definitions.

## Set up a remote Device

You can do the whole setup from another computer. On the Device, run:

```sh
sudo barkvisor sign-in-code
```

It prints the Device's addresses and a one-time code. Open one of the addresses, for example `http://192.168.1.10:7777`, and enter the code. It shows that the Device is yours.

During setup the code works for 60 minutes, and only once. Running the command again replaces it. On Windows, leave out `sudo` and use a terminal opened as administrator. For a portable Linux install, run it as the user that runs BarkVisor.

### Choose a secure address

Passkeys work only at an HTTPS hostname or at `localhost`. At a plain address like the one above, the passkey step asks how you will open BarkVisor from now on:

![Ways to open BarkVisor](img/setup-secure-address.png)

- **With Tailscale:** BarkVisor turns on [Tailscale Serve](https://tailscale.com/docs/reference/tailscale-cli/serve) for this Device and gives you its `https://` address. Both computers need Tailscale. If Tailscale wants you to allow HTTPS first, the page links to that. If BarkVisor may not change Tailscale, the page shows the command to run on the Device.
- **With my own domain:** for a web server, such as Caddy or nginx, that already serves a domain with HTTPS and passes requests on to BarkVisor. It must pass on the original `Host` header. Caddy does this by itself; nginx needs `proxy_set_header Host $host;`.
- **With a tunnel from this computer:** the page shows an `ssh` command. While it runs, open `http://localhost:7777` on your computer. Port 7777 must be free there.
- **Decide later:** finish setup without a passkey. Each sign-in then takes a new one-time code, and the Dashboard reminds you to add a passkey.

Before you leave the page, BarkVisor checks that the new address reaches this Device. You stay signed in there and carry on where you were.

A passkey works only at the address where you added it, so use that address for later sign-ins. If you open another one, the login page links to the right one.

## 1. Name the Device

![Setup welcome screen](img/setup-welcome.png)

Confirm the **Device name** and click **Continue**. This creates the first Device in a new Home.

On a private computer, you can select **skip sign-in on this computer**. Setup still registers a passkey; afterward, direct local connections can enter without signing in. Network connections still require sign-in. You can change this under [Settings → Security](settings-security.md).

## 2. Add a passkey

![Add a passkey](img/setup-passkey.png)

Click **Add passkey** and confirm with Touch ID, Windows Hello, or your password manager. If the page asks how you will open BarkVisor instead, [choose a secure address](#choose-a-secure-address) first. The web console uses a passkey instead of a username and password.

If setup was interrupted after this step, reopen the same address. The wizard picks up at the Library step. In another browser it first asks you to sign in with the passkey or a [one-time code](settings-passkeys.md#sign-in-without-a-passkey).

## 3. Choose the image Library folder

![Image Library folder](img/setup-library.png)

Keep the suggested folder or click **Browse** to choose another. Click **Save folder**, then **Continue**.

This folder stores downloaded and uploaded OS images. It is separate from your VM disks. You can change it later under **Settings → Library**.

## 4. Sync the catalog

![Image catalog](img/setup-catalog.png)

Click **Sync catalog** to load the list of available images and templates, then **Continue**. This fetches the catalog, not every OS image.

You can also click **Skip** and sync later from **Settings → Repositories**.

## 5. Open the Dashboard

![Setup complete](img/setup-ready.png)

Click **Launch Dashboard**. BarkVisor signs you in and opens the Dashboard.

Next, [create your first VM](getting-started-quickstart.md) or [install an App](using-apps.md).

## After setup

Use the same web address each time you return. Sign in with your passkey unless your connection is allowed to skip sign-in. Add more passkeys under **Settings → Passkeys**.

NAT networking is ready without extra configuration. For bridged networking on macOS or Linux, follow [Networks](using-networks.md).

Stopping BarkVisor leaves running VMs alive. To shut down a VM, use its **Stop** action in the console.
