## Summary

<!-- What does this change and why? Link the issue. -->

## Tests

<!-- Which test targets did you run? Paste the summary lines. -->

## Safety checklist

- [ ] Does not delete files, erase/create/clone simulators or signal processes Loadvian did not start
- [ ] Does not let an agent or MCP client approve its own request or bypass admission or leasing
- [ ] External commands go through `KnownCommand` + `CommandRunner` (argv, timeout)
- [ ] No new third-party dependency (or it was agreed in an issue)
- [ ] User-facing strings are localized (English and Turkish)
- [ ] Docs updated where behaviour changed
