# M20-R1 — Independent difference review, record

Date: 2026-12-24 · Auditor: Claude Fable 5.2, session separate from the implementation and from the first audit, read-only · Audited: `735a406c1951333048627e919ab30e499fd2daf4`, difference `221e1fc..735a406` · Full report (Turkish): <https://claude.ai/artifact/QaTUhSfqpzkD4SvU3BkGv6>

This page was written by the implementing session. It records the auditor's results and the Product Owner's decision and does not add a judgement.

| Decision | Auditor | Product Owner, 2026-12-25 (D-416) |
|---|---|---|
| Development technical acceptance of M20 | GO | **GO** at `735a406`; documents `fc76b22` |
| F-1, F-2, F-3 | Remediated | **Closed** |
| Production eligibility of package tools | NO-GO, evidence of V-4007 missing | NO-GO, pending V-4007 |
| Local signed candidate | CONDITIONAL GO | CONDITIONAL GO |
| Public release | NO-GO | NO-GO |

New findings: 0 Critical, 0 High, 0 Medium. Four observations, none blocks the acceptance:

| No. | Severity | Observation | Answer |
|---|---|---|---|
| N-1 | Low, theoretical | The exception for system programs rests on undocumented kernel behaviour; the path proves where a program lies, not what it does | Assumptions written into D-413; counter in the backlog (TD-4016) |
| N-2 | Info | A process that runs `exec` with the same name again is not noticed. Use that starts after the check is not seen: closed for build output, which is sealed first; for package caches part of TD-4005 | Recorded |
| N-3 | Info | A real check took 0.98 to 1.04 s here (30 repeats, 453 processes), about one second per item | Recorded: look at the progress text of Smart Optimize with many items |
| N-4 | Info | The list of checksums lies inside the evidence folder: it prevents accidents, not intent. The trial uses debug binaries. The insides of folders such as `node_modules` are not compared | The checksum of every `MANIFEST.json` is written into the report of V-4007 |

## What was and was not checked

- **Run by the auditor on `735a406`:** 334 targeted Swift tests and the 6 Python tests of the evidence tool, no failure. The parallel output did not show skipped tests, so none is counted as passed by the auditor.
- **Not run by the auditor, only read:** the full suite (967 total, 955 passed, 12 skipped), the scripts' tests, the performance numbers, and the refusal of the trial paths by the release build. Raw output of the full suite: `build/validation/full-test-735a406/` on the reference Mac.
- **Scope:** the difference only. M20 as a whole was not audited again.
- **Independence:** a separate session, but a model of the same provider. There was no audit across providers.
