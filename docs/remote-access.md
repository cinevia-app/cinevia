# Watching away from home

German version: [remote-access.de.md](remote-access.de.md).

Your library stays at home. The app connects directly to your server; no movie, title or access passes through anybody else's service.
You need: a server with version 2.2.0 or newer, access to your router, about ten minutes.

## 1. Switch it on

In the browser at `https://<server>:8443/web/`, "Pairing", section "Access from the internet", **Switch on**. The server opens a separate port at once, usually
48443; no restart is needed. Only watching is possible through this port; setup, administration and pairing do not exist there. The page then guides you
through the next steps.

With Docker, also add `"48443:48443"` under `ports`, unless the container uses the host's network (`network_mode: host`).

## 2. Forward the port in the router

Forward **TCP 48443** to the machine Cinevia runs on, port 48443. **Never forward the normal port (`port`, usually 8443)**, never set up an
"exposed host" or DMZ. Give the machine a fixed address in the home network first (often "always assign the same IPv4 address").

| Router | Where |
|---|---|
| FRITZ!Box | `http://fritz.box` ▸ Internet ▸ Permit Access ▸ Port Sharing ▸ Add Device for Sharing ▸ choose the machine ▸ New Sharing ▸ Port Sharing, TCP, port 48443 to 48443, same port outside |
| Telekom Speedport Smart 4 | `http://speedport.ip` ▸ Internet ▸ Portfreischaltung ▸ port redirection and forwarding: name, device, public port 48443 to 48443, Save |
| UniFi | Settings ▸ Policy Engine ▸ Port Forwarding (Network 9.4; in version 10 Settings ▸ Policy Table ▸ Create New Policy ▸ Port Forwarding): external port 48443, address and port of the machine, TCP |
| Others | Look for "port forwarding", "port mapping", "virtual server" or "NAT" |

Names differ between versions.

## 3. Test

In the same section, **Test access**. A service outside your home, `reach.juergenkoller.software` run by the makers of Cinevia, tries exactly
this one connection, and only when you press the button. It learns the IP address of your line, the port number and the public key of your server; nothing else, and it keeps no record.

| Result | What to do |
|---|---|
| Reachable | Continue with step 5 |
| Router lets it through, address missing or wrong | Step 4 |
| Something else answers | The forward points to another device or port |
| Nothing gets through | Check step 2; if it is right, see "When no forward is possible" |
| Test service does not answer | Says nothing about your access, try later. By hand: on a phone with Wi-Fi off, open `https://<your address>:48443/`. A certificate warning means that the connection gets through |

The test covers IPv4. You can run the service yourself (`services/reach-check`) and enter it as `"awayCheck"` in `configuration.json`. `"awayCheck": ""` switches
the test off; the page then describes it by hand.

## 4. Enter the address

The address of most lines changes now and then. A DynDNS name stays the same; many routers include one (FRITZ!Box: MyFRITZ!) or work with a
provider of your choice.

Enter the name in the same section and save. If the router uses another port outside, add it: `name.of-your-router.example:443`. Then test again.

Optionally set `"awayMbits"` in `/etc/cinevia/configuration.json` to about 80 % of your upload in Mbit/s (then restart), so that a movie does not slow down the whole house.

## 5. Invite

"Pairing" ▸ "Invite a device away from home". Send the link only to the person it is for: whoever redeems it first gets in.
"End access" stops it at once, also a running movie.

| Recipient | How |
|---|---|
| iPhone, iPad | tap the link, "Connect" |
| Mac | open the link, "Open in Cinevia", "Connect" |
| Apple TV with an iPhone in the same Wi-Fi | open the invitation in Cinevia on the iPhone, "Set Up an Apple TV", scan the QR code on the TV |
| Apple TV without the app on the phone | open the link on a phone or computer and type the code it shows (20 characters, valid as long as the link) |

The short code (16 characters, ten minutes) is for reading out on the phone.

**Inviting from the Apple TV:** tick "May invite" once under "My devices". The Apple TV then shows a QR code under Settings ▸ "Invite Someone". Scan it with a
phone and share the link with Messages, Mail or AirDrop. Such an invitation is valid for one day.

**Only after your approval:** with "New devices wait for my approval", a new device can watch only after you approve it in the web interface. That also protects
you if a link falls into the wrong hands. You do not get a message.

## 6. Your own devices

Tick "Also away" under "My devices" and open Cinevia on the device once at home. That is all: it fetches its access by itself and switches over on its own.

## When no forward is possible

- **The provider shares the address (DS-Lite, CGNAT).** Signs: the router shows a DS-Lite tunnel, or a different internet address than the test. No
  forward for IPv4 helps then. Ask the provider for a public IPv4 address or "dual stack"; some offer it on request, some only in certain contracts.
- **IPv6** works without IPv4 if both sides have it: open the port for the machine's IPv6 address in the router and enter a name that leads to it. There is
  then only the link, no code, and the test does not cover it.
- **Router behind router:** the outer one has to forward to the inner one, or run as a modem (bridge mode).
- **VPN** (for example WireGuard, built into many routers): devices then are in the home network, and steps 1 to 5 are not needed.

## How good will it look?

Your **upload** decides. A typical Blu-ray needs 20 to 35 Mbit/s, 4K discs often more than 60. On mobile data, a Blu-ray uses about 12 GB per hour.

## Switching it off

**Switch off** in the same section, and delete the forward in the router. Running movies away from home stop at once. Invited devices stay set up and work
again after switching on; "End access" removes them for good. After restoring a backup on a new computer the access stays off until you switch it on there. Security in detail: [SECURITY.md](../SECURITY.md).
