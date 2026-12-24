# Tern-related repository

## Deploy or refresh this machine's Tern environment

1. Run `./scripts/deploy.sh`.
   Done when it exits 0.
2. Run `./scripts/doctor.sh`.
   Done when it exits 0 with all three plugins marked `ready`. Report any remaining warning lines to the user.
3. Tell the user to restart Tern, or run the command palette actions **Reload settings** and **Reload plugins**.

For a deployment failure, manual setup, plugin details, or which settings are intentionally machine-local, read `README.md`.
