# Security

This app stores an Amazon session cookie and can turn your Alexa devices on and off. A copy of `~/.alexa-menubar` is enough to do that until the session is revoked.

## What stays on your Mac

- `cookie.json` is the Amazon login. The installer creates `~/.alexa-menubar` mode `700` and the cookie file mode `600`.
- The helper and the sign-in proxy bind to `127.0.0.1` only. Menu actions also require the random token in `token.json`.
- The log redacts lines that look like cookies, tokens, or passwords. Do not paste `cookie.json`, `token.json`, or `helper.log` into an issue.

## Reporting a problem

If you find a way this app exposes the Amazon session, accepts commands from another machine, or leaks credentials into the log, open a [private security advisory](https://github.com/amit-springboard/alexa-macbook-menubar/security/advisories/new) on this repository. Describe the issue without attaching your `~/.alexa-menubar` folder.

For a bug that does not expose credentials, use a normal GitHub issue.
