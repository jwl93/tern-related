# Tern-related repository

## Deploy or refresh this machine's Tern environment

1. Run `./scripts/deploy.sh`.
   Done when it exits 0.
2. Run `./scripts/doctor.sh`.
   Done when it exits 0 with all plugins marked `ready`. Report any remaining warning lines to the user.
3. Tell the user to restart Tern, or run the command palette actions **Reload settings** and **Reload plugins**.

For a deployment failure, manual setup, plugin details, or which settings are intentionally machine-local, read `README.md`.

## Never commit sensitive information

The repository may be made public. Never put real secrets or private identifiers in tracked files, docs, tests, commit messages, or commit author fields:

- No API keys, tokens, passwords, session cookies, private keys, or `.env` contents.
- No real server IP addresses, hostnames, SSH user names, key paths, or inventory. Use RFC 5737 / RFC 3849 documentation addresses (`203.0.113.0/24`, `198.51.100.0/24`, `192.0.2.0/24`, `2001:db8::/32`), `example.com`, and `example` users.
- No personal emails, real account IDs, phone numbers, addresses, or real watchlists/holdings. Use placeholders such as `dev@example.com`.
- Keep machine-local paths, `settings.json` backups, plugin runtime KV (`plugin-data/`), and logs out of git.

Before committing or pushing, scan the diff and history (`git diff`, `rg` for the classes above); when an example needs a host, pick a documentation address instead of a real one.
