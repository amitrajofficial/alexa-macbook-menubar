# Alexa menu bar

Control Alexa smart home devices from the macOS menu bar. One script installs everything into your home folder: a small background helper, a [SwiftBar](https://swiftbar.app) plugin, and a local Amazon sign-in. No admin password.

This is an unofficial client. It signs in with your Alexa account through [alexa-remote2](https://github.com/Apollon77/alexa-remote2), the same kind of session the Alexa website uses. It is not an Amazon or Alexa product, and a change on Amazon’s side can break sign-in until that library is updated.

## What you can do

From the light-bulb menu:

- Turn lights, plugs, and switches on or off
- Set brightness, colour, and white tone on devices that support them
- Star favourites (hold Option on a simple on/off device)
- Run Alexa routines
- Refresh device state, or sign out of Amazon on this Mac

The menu icon shows how many lights are on.

## Requirements

- macOS on Apple silicon or Intel
- An Amazon account that uses Alexa
- Internet access the first time, so the installer can download Node.js (only if you do not already have Node.js 18 or newer) and SwiftBar (only if it is not already installed)

## Install

```bash
git clone https://github.com/amit-springboard/alexa-macbook-menubar.git
cd alexa-macbook-menubar
bash install-alexa-menubar.sh
```

The installer asks which Amazon site your account uses (amazon.in, amazon.com, amazon.co.uk, and so on), then:

1. Downloads an official Node.js build into `~/.alexa-menubar` when needed, and checks its checksum
2. Installs `alexa-remote2` 8.1.1
3. Starts the helper now and at every login
4. Downloads SwiftBar into `~/Applications` when you do not already have it, and checks its checksum
5. Adds the menu bar plugin and opens Amazon sign-in if you are not already signed in

Sign in in the browser window that opens (`http://127.0.0.1:3001/`). When Amazon accepts the login, the light bulb appears in the menu bar within a few seconds. SwiftBar may ask for permission the first time it runs.

Running the script again updates the helper and plugin. Your saved login and settings stay in place.

## Uninstall

```bash
bash install-alexa-menubar.sh uninstall
```

That removes the background helper and the menu bar plugin. It leaves three things behind:

- `~/.alexa-menubar` — your Amazon login, settings, and the downloaded Node.js. Delete this folder to remove them.
- SwiftBar, if you still want it for other plugins. Drag `SwiftBar.app` to the Trash otherwise.
- The LaunchAgent that only opened SwiftBar at login is removed with the helper.

## Where your data lives

Everything this app stores is under `~/.alexa-menubar` (mode `700`):

| File | What it is |
| --- | --- |
| `cookie.json` | Amazon session. Mode `600`. |
| `config.json` | Amazon site, language, and local ports. Written once. |
| `token.json` | Random token the menu sends with actions. Mode `600`. |
| `favs.json` | Starred devices. |
| `helper.log` | Helper log. Login material is redacted. |
| `node/` | Private Node.js install, only if you did not already have Node.js 18+. |

The helper listens on `127.0.0.1:3457`. The sign-in proxy listens on `127.0.0.1:3001`. Both refuse requests that are not from this Mac. Change `port` and `proxyPort` in `config.json` if those ports are taken, then run the installer again.

To use a different Amazon site later, edit `amazonPage`, `alexaServiceHost`, and `baseAmazonPage` in `config.json`, sign out from the menu (or delete `cookie.json`), and run the installer again. If Amazon cannot find the account during sign-in, set `baseAmazonPage` to your own Amazon site (for example `amazon.in` or `amazon.de`) and run the installer again.

## Privacy

Your Amazon password is typed only into Amazon’s own page. This app stores the session cookie Amazon returns and uses it to list devices and send on, off, brightness, colour, and routine commands. Those cookies stay in `~/.alexa-menubar` on this Mac. The menu never contacts a server of ours; there is no account, phone-home, or analytics.

Treat a copy of `~/.alexa-menubar` like a logged-in browser profile. Anyone with that folder can control the Alexa devices on that account until you sign out here and sign out of other Amazon sessions.

## Troubleshooting

The menu says the helper is not running:

```bash
launchctl kickstart -k "gui/$(id -u)/com.alexa-menubar.helper"
```

Or open the log:

```bash
open ~/.alexa-menubar/helper.log
```

Amazon sign-in never finishes, or the menu stays on “Connecting”:

- Complete every prompt in the browser, including a second factor or a captcha.
- Confirm `config.json` matches the Amazon site you use. A US account on `amazon.in` will not sign in.
- Sign out from the menu and run the installer again.

“Amazon is busy” means Alexa rate-limited this Mac. Wait about a minute and try the click again. The helper already slows its own refresh so background updates are less likely to trip that limit.

A device missing from the menu is one the helper cannot switch: it lists enabled devices that support power or brightness, and it skips Echo speakers themselves (`ALEXA_VOICE_ENABLED`). Routines are listed separately.

## How it is put together

`install-alexa-menubar.sh` is the whole app. It writes three pieces into your home folder:

- `helper.js`, a Node process started by a LaunchAgent (`com.alexa-menubar.helper`). It talks to Amazon’s Alexa GraphQL API and answers the menu on localhost.
- `alexa.30s.sh`, a SwiftBar plugin that renders the menu from `http://127.0.0.1:3457/swiftbar` every 30 seconds. Clicks are `POST`s back to the helper, checked with the token in `token.json`.
- A second LaunchAgent that opens SwiftBar at login.

## Third-party software

The installer downloads these only when they are missing, from their official URLs, and checks the checksum before using them:

- [Node.js](https://nodejs.org) current 22.x macOS build
- [SwiftBar](https://github.com/swiftbar/SwiftBar/releases) (the copy recorded by Homebrew’s cask API, with a pinned fallback)

Device control uses [`alexa-remote2`](https://github.com/Apollon77/alexa-remote2) version 8.1.1, installed with npm into `~/.alexa-menubar`.

## License

[MIT](LICENSE)
