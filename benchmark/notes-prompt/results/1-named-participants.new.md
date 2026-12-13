Title: Release Readiness and Export Fix for Thursday Ship

## Summary
The group reviewed the release. Jane Cooper reported that the Keycloak upgrade was done and the login flow passed QA the day before. Marcus Lee said the export still timed out for workspaces over about fifty thousand rows, and he planned to move it to a background job.

They agreed to ship on Thursday if the export fix landed by Wednesday, and otherwise to slip to the week after. Still open were when to tell beta customers about the new login screen, which You said they would check with support, and who would update the help article for the login page.

## Action Items
- [ ] Move the export to a background job so large workspaces no longer time out (00:00:26) [owner:: Marcus Lee] [due:: 2026-12-09]
- [ ] Ping You when the export fix is up for review (00:00:50) [owner:: Marcus Lee]
- [ ] Check with support about when to tell beta customers about the new login screen (00:01:01) [owner:: You]
- [ ] Write the release note (00:01:14) [owner:: You] [due:: 2026-12-09]

## Decisions
- Ship on Thursday if the export fix lands by Wednesday, otherwise the week after (00:00:44)

## Open Questions
- Should beta customers be told about the new login screen before or after the release? Raised by Jane Cooper; You will check with support (00:00:55).
- Who will update the help article for the login page? Jane Cooper raised it and Marcus Lee said "we should probably do that at some point", but no owner or date was set (00:01:06).
