# AGENTS.md — SDR Telemetry Wiki Schema

This file tells the LLM how to maintain the wiki in `docs/` (workspace root).

---

## Project Context

SDR Mesh Network (fy115_mesh) — UAV swarm wireless mesh using Software Defined Radio.

Key components:
- **mesh_mac** — kernel driver (Split MAC, High MAC)
- **batman-adv** — L2 mesh routing protocol
- **telemetry server** — Go backend, Angular frontend
- **BMS** — Battlefield Management System integration
- **Hardware** — drones with WiFi NICs (BCM4345, MT7916, MT7612U)

---

## Directory Structure

```
docs/
├── AGENTS.md      # This file — schema
├── index.md       # Content catalog (you update this)
├── log.md         # Chronological log (append-only)
├── raw/           # Original sources — NEVER modify
│   ├── specs/     # Formal specs (SRS, SDS, API)
│   ├── guides/    # Operational guides
│   ├── design/    # System design docs
│   ├── plans/     # Test/experiment plans
│   ├── reports/   # Implementation/test reports, experiments, comparisons
│   └── outputs/   # .pptx, .png, .csv, .html, scripts (binary outputs)
└── wiki/          # LLM-generated knowledge — you own this
    ├── overview.md
    ├── entities/  # Hardware, software modules, protocols
    ├── concepts/  # Architectural concepts, design patterns
    ├── sources/   # Summaries of each raw/ document
    └── comparisons/ # Analysis and comparisons
```

---

## Wiki Page Format

Every wiki page uses this frontmatter:

```yaml
---
title: Page Title
type: entity | concept | source | comparison | overview
tags: [tag1, tag2]
sources: [raw/path/to/source.md]
updated: YYYY-MM-DD
---
```

---

## Operations

### Ingest — processing a new raw source

1. Read the source from `raw/`
2. Discuss key takeaways with the user
3. Create a summary page in `wiki/sources/`
4. Create or update relevant pages in `wiki/entities/` and `wiki/concepts/`
5. Add cross-references (`[[page-name]]` links) between affected pages
6. Update `index.md`
7. Append to `log.md`

### Query — answering questions

1. Read `index.md` to find relevant pages
2. Read those wiki pages
3. Synthesize answer with citations
4. If the answer is valuable, file it as a new wiki page

### Lint — health check

Run `./docs/wiki_lint.sh` to check:
- Raw sources without wiki summaries
- Orphan wiki pages (no matching raw)
- Wiki pages missing frontmatter
- Broken `[[links]]`

Also look for:
- Contradictions between pages
- Stale claims superseded by newer sources
- Important concepts mentioned but lacking their own page

### Detecting New Files

When new `.md` files are added to `raw/`, they won't have matching `wiki/sources/` pages.
Run `./docs/wiki_lint.sh` to detect gaps, then ingest following the Ingest workflow above.
Or check git: `git diff HEAD~1 --name-only -- raw/` to see recently added raw files.

---

## Conventions

- Use `[[page-name]]` for cross-references (Obsidian-compatible)
- Source summaries: one page per raw document, in `wiki/sources/`
- Entity pages: one page per hardware component, software module, or protocol
- Concept pages: one page per architectural concept (Split MAC, LAA, MACsec, etc.)
- Comparisons: structured tables with test conditions documented
- All dates in `YYYY-MM-DD` format
- Log entries: `## [YYYY-MM-DD] action | description`
