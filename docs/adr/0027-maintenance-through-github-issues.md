# 0027 — Maintenance reaches the owner as GitHub issues

- **Status:** Accepted
- **Date:** 2026-12-26
- **Issue:** #997, #540
- **Requirements:** NFR-MNT-1, NFR-SEC-1
- **Decisions:** [D-39](../../requirements/decisions.md)
- **As built:** [`docs/operations/maintenance.md`](../operations/maintenance.md)

## Context

No recurring task may depend on an AI assistant or on somebody remembering it. A scheduled run that
only turns red is not enough: the weekly image scan was red for twelve weeks and nobody acted.

## Decision

A daily workflow opens an issue assigned to the owner when a task is due or a check fails. Closing
a task's issue means done, so the next date needs no stored state. A check's issue closes itself.
Secrets stay in jobs that cannot write issues. The workflow re-enables the workflows, so that
GitHub does not switch the schedules off after 60 days without activity.

## Consequences

- An issue closed without the work is believed. Accepted with one owner.
- The issues are public: they name the task and the host, never a key or an account.
- If GitHub stops running the schedule, nothing here says so. An outside check is owed before
  production (#993). That re-enabling also resets the 60-day timer is not documented by GitHub.

## Alternatives

- A calendar: depends on somebody keeping it, and does not see faults.
- An outside monitoring service: another account and key to maintain. Still wanted for production.
