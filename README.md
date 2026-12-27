# agent-dotfiles

Personal skills, rules, and helper scripts for AI coding agents (`agy` / Antigravity, and future `claude` / `codex` configs).

## Layout

```text
.
├── install.sh           # Idempotent symlink (or --copy) installer
├── shared/
│   └── skills/          # Harness-agnostic skills linked into all installed agents
└── agy/
    └── skills/
        └── council/     # Antigravity (Gemini) as 4-model Council Leader
```

## Install on a server running `agy`

```bash
git clone https://github.com/leonardo/agent-dotfiles.git ~/.agent-dotfiles
~/.agent-dotfiles/install.sh
```

What `install.sh` does:
- Links every file under `agy/skills/` (and `shared/skills/`) into real directories under `~/.gemini/config/skills/` (preserving any local `scorecard.jsonl` outside the repo).
- Ensures `.council_runs/` is in `~/.config/git/ignore`.
- Checks whether `python3`, `claude`, `codex`, and `grok` are available in the non-login `PATH` used by `fanout.sh`.

### Options

- `./install.sh --only agy` — install only Antigravity (`agy`) skills.
- `./install.sh --copy` — copy files instead of symlinking (useful if a sandbox/container disallows symlinks).

### Updating later

```bash
git -C ~/.agent-dotfiles pull
~/.agent-dotfiles/install.sh
```
*(Edits to existing files take effect immediately on `git pull`; re-running `install.sh` picks up newly added files or skills.)*
