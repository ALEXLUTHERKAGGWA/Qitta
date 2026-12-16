# Qitta 0.5.1 verification

The follow-up migration adds neuter-exception deadlines to the health reminder window, limits open automatic chat reports to one per conversation, and quarantines a corrupt listing when its pair cannot be resolved. Regression tests exercise the real SQL actions and show that the rest of a health batch still runs. The tests also check that a blank cancellation uses the default reason, contact validation agrees with SQL, and a rescuer's outgoing application shows its date.

On a browser with no saved language, sign-in follows the profile locale. Only a signed-in toggle schedules an email preference update. The public catalogue and terms requests bypass Auth. The catalogue and workspace initialize in parallel, and the unsigned agreement and public promise load clauses on demand.

## 0.5.0 checks

The 125-test suite applies the consolidated schema in PGlite with Supabase-style default grants. A separate test installs the six archived migrations, creates and signs an agreement, applies the upgrade, and checks the original file reference and access.

| Area                 | Checks                                                                                                                                                                                                                  |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Listing safety       | Arabic and Eastern Arabic digits are masked by the real chat action. Reservation and phone text stays in an admin proposal while the public copy remains unchanged.                                                     |
| Account deletion     | Codes are service-only, session-bound and single-use. An existing authorized job can resume after a partial deletion.                                                                                                   |
| Agreements           | Adopter-only signatures cannot unlock PDFs or handover. Only the owning rescuer can countersign. Confirmations record the name and time and queue both copies.                                                          |
| Queries and controls | Participant workspaces omit unrelated catalogue records. Catalogue search finds cats beyond the first page, and admin flag pages have stable cursors. Chat and tail input validation and contact quotas are covered.    |
| Video                | A generated portrait H.264 MP4 remained playable after its location tag was stripped. Physical iPhone capture, MOV conversion and playback on a configured deployment require device testing.                           |
| Release              | TypeScript, standard Next.js and Sites Worker builds, plus the public preview. The privacy and agreement require operator review. SMS, email and the scheduler require a connected Supabase project and provider tests. |

See [Operations](docs/operations.md) for the launch checklist and [Setup](docs/setup.md) for the two database paths.
