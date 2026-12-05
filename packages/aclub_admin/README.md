# aclub_admin

Administrative CLI for aclub2. It seeds emulator/production data, loads the
markdown event templates that ship with the app, and provides a few read-only
helpers for inspecting Firestore.

Run it from the repository root:

```bash
dart run packages/aclub_admin/bin/admin.dart <command> [options]
```

or from this package:

```bash
dart run bin/admin.dart <command> [options]
```

## Connecting to Firestore

The CLI connects to the Firestore emulator by default
(`localhost:8080`, or `FIRESTORE_EMULATOR_HOST` when set). Global options go
before the command:

| Option | Meaning |
|---|---|
| `-p, --project <id>` | Firebase/GCP project ID (default `aclub2`) |
| `-e, --emulator <host:port>` | Emulator address (default `localhost:8080`) |
| `--[no-]use-emulator` | Connect to the emulator (default on) |
| `--prod` | Target the real project; overrides `--use-emulator` |

```bash
# Emulator (default)
dart run packages/aclub_admin/bin/admin.dart templates list

# Production
dart run packages/aclub_admin/bin/admin.dart --prod templates list
```

Production access uses Application Default Credentials. Make sure
`gcloud auth application-default login` has been run and that the account can
write the `templates` collection.

## Commands

| Command | Purpose |
|---|---|
| `seed` | Seeds sample sections, events, users, and templates. `--reset` clears first; `--users`, `--events`, `--templates-dir` tune the data. |
| `reset` | Clears sections, events, and templates (emulator/testing). |
| `stats` | Prints collection document counts. |
| `list-sections` | Lists sections. |
| `list-events -s <section>` | Lists events in a section. |
| `sync-search-tokens` | Re-syncs directory `searchTokens` on member docs from user profiles (`-s <section>`, `--dry-run`). |
| `templates list` | Lists templates; `-l en` filters by language, `--json` for scripts. |
| `templates import` | Creates/updates templates from markdown files. |
| `templates export` | Writes Firestore templates back to markdown files. |
| `templates delete <id> --yes` | Deletes one template. |

`seed` reads templates from `content/templates` by default. It uses
`createdBy: admin` for new templates and replaces existing template documents
with the same IDs.

## Template files

Template source lives in the repository at `content/templates/<language>/<slug>.md`.
Each file is YAML front matter followed by the markdown body that is inserted
into event descriptions:

```markdown
---
title: "Trip Warm-Up: What to Bring"
id: what-to-bring-en          # optional
language: en                  # optional
---
# What to Bring

- **Layers**: base layer, insulating mid-layer, waterproof shell
- **Food & water**: 2 L minimum, plus snacks
```

- `title` is required.
- `language` defaults to the parent folder name. Only `en` and `fr` are
  supported.
- `id` defaults to `<slug>-<language>`, where `<slug>` is the kebab-case file
  name (`what-to-bring.md` → `what-to-bring-en`). IDs must be lowercase letters,
  digits, and dashes. Keep them stable: they are the Firestore document IDs, so
  renaming a file without setting `id` creates a new template.
- Files are read recursively; only `*.md` files are considered.
- Duplicate IDs, missing titles, empty bodies, and unsupported languages abort
  the import before anything is written.

## Importing templates

```bash
# See what would change without writing
dart run packages/aclub_admin/bin/admin.dart templates import --dry-run

# Apply (default: files win)
dart run packages/aclub_admin/bin/admin.dart templates import

# Also delete templates that have no file, after confirmation
dart run packages/aclub_admin/bin/admin.dart templates import --prune --yes

# Import from somewhere else, e.g. an export of production
dart run packages/aclub_admin/bin/admin.dart templates import /tmp/templates
```

Options:

| Option | Meaning |
|---|---|
| `--if-exists update` | Overwrite existing templates (default). Unchanged templates are not rewritten, so `updatedAt` only changes when content does. |
| `--if-exists skip` | Leave existing templates untouched. |
| `--if-exists fail` | Abort if any template already exists. |
| `--as <userId>` | `createdBy` for newly created templates (default `cli`). Updates preserve the original author. |
| `--dry-run` | Print the plan and exit without writing. |
| `--prune` | Delete templates whose IDs have no matching file. Requires `--yes`. |
| `-y, --yes` | Confirm deletions. |

Imports are idempotent: re-running without content changes reports every file
as `unchanged`. Updates keep the existing `createdAt`/`createdBy` and bump
`updatedAt`.

## Exporting templates

```bash
# Write to content/templates
dart run packages/aclub_admin/bin/admin.dart templates export

# Write to another directory, or only one language
dart run packages/aclub_admin/bin/admin.dart templates export /tmp/templates -l en
```

Exported files use the same layout and front matter as the checked-in content,
so they can be reviewed, edited, and imported again. This is the easiest way to
copy templates from production into the repository:

```bash
dart run packages/aclub_admin/bin/admin.dart --prod templates export /tmp/templates
# review the diff, copy the files into content/templates, then:
dart run packages/aclub_admin/bin/admin.dart templates import
```

## Tests

```bash
dart analyze
dart test
```

`test/template_source_test.dart` covers front-matter parsing, validation,
import planning, export round-tripping, and the checked-in
`content/templates` files.
