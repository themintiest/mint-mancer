# MintMancer

Offline Windows desktop app for local AI image upscaling.

| Folder | What | Instructions |
|---|---|---|
| `app/` | Flutter **App**: UI, settings, the Job queue | `app/CLAUDE.md` |
| `engine/` | Python **Engine**: runs Jobs, talks to the App over JSON-RPC stdio | `engine/CLAUDE.md` |
| `protocol/` | `protocol.schema.json`: the App ↔ Engine protocol, shared by both sides' tests | |
| `installer/` | Windows installer: the Inno Setup script and the payload it bundles | `installer/README.md` |
| `docs/` | Private planning: gitignored, its own repo, present only on maintainer machines | |

Project-wide rules live in `.claude/rules/`: `architecture.md` (boundaries, ownership, import direction), `code-organization.md` (file names and layout), `testing.md` and `security.md`.

## Workflow

- One branch per task, `task-<id>-<slug>`, merged through a pull request.
- Sign off every commit (`git commit -s`); CI rejects unsigned commits.
- Name things with the domain terms in `docs/GLOSSARY.md` (App, Engine, Job, Model, Architecture, Device, Target scale, …) in code, tests and commit messages.
- Content from `docs/` stays in `docs/`. Commits, code comments and PR descriptions in this repo describe the change on its own terms, without task text, ADR text or internal notes.
- One `.gitignore` at the repo root. Anchor subproject rules (for example `/app/build/`).
- Before pushing, run the checks in `app/CLAUDE.md`, `engine/CLAUDE.md` and/or `installer/README.md` for each part you touched.

## Agent skills

### Issue tracker

Tasks are tracked as local Markdown files in `docs/tasks/`, which are private and not in this repo. Never use GitHub Issues. See `docs/agents/issue-tracker.md`.

### Triage labels

Default vocabulary: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `docs/GLOSSARY.md` and `docs/adr/`. Both are private: `docs/` is gitignored here and tracked in its own repo (`themintiest/mint-mancer-docs`). See `docs/agents/domain.md`.
