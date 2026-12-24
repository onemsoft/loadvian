# M20 — Independent review, record

Date: 2026-12-24 · Auditor: Claude Fable 5.2 in a separate session, read-only · Audited: `4cab058107c3adc56f43652452e189597ec906b3`, base `ba06716` · Full report (Turkish): <https://claude.ai/artifact/USqWFsm35qahzEwt2uuZxN>

This page was written by the implementing session of M20-R1. It records the auditor's results and does not add a judgement. There was no audit by a model of another provider.

| Decision | Result |
|---|---|
| Development acceptance of M20 | CONDITIONAL GO |
| Production eligibility of a package tool | NO-GO, none is opened |
| Signed local candidate of this SHA | NO-GO |
| Public release | NO-GO |

Product Owner, 2026-12-24: M20 stays open; F-1, F-2 and F-3 are handled together in M20-R1; M21 does not start.

| No. | Severity | Finding | Answer |
|---|---|---|---|
| F-1 | Medium | The decision "not in use" before a deletion rests on an undocumented kernel call and a loop that cannot tell an error from the end of the list. Also affects build output, which is released. Theoretical, not reproduced | D-413 |
| F-2 | Medium | A package cache of which most is left is reported as "Deleted". Closed tools only | D-414 |
| F-3 | Low | The second run overwrote the before/after evidence of the real cleanup for all four tools; the report said so for one file only | D-415; `m20-real-world-validation.md` corrected |
| F-4 | Low | Free space can look up to 60 s too high | TD-4012 |
| F-5 | Low, older than M20 | `approval.decide` can be sent twice when an answer is lost | TD-4013 |
| F-6 | Info | D-412 promised a 5 s age; the limit that holds is 30 s | Text of D-412 corrected |
| F-7 | Info | Six npm logs shortly before the trial, origin unknown | TD-4014, origin found: scripts of another project |

Confirmed by the auditor and not changed in M20-R1: the switch per tool (D-410), the repeat after a broken pipe, the test against the older version (TD-4010).
