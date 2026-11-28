# SbCascade — Agent Guide

## Project topology

`sorrowbacon-next-ts/` is the frontend, `sb_cascade/` is the CMS API, and `sb-site/` owns deployment. Host nginx routes the frontend to port 3000 and the CMS to port 4000; PostgreSQL runs in the container stack.

Deployment uses `../sb-site/deploy.yml` on `maxwell.cleaver.ca`. Read `VERSION` and `../sorrowbacon-next-ts/VERSION` for release versions; keep them aligned for deployment.

## Commands and references

- `mix precommit` is the local quality gate before pushing; inspect its definition in `mix.exs` for current checks.
- `mix test --failed` reruns failed tests.
- Use [the project reference](docs/project-reference.md) for build, CI, configuration, and source locations when relevant.
