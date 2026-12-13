Title: Release Readiness and Export Fix

## Summary
The team reviewed release status. The Keycloak upgrade was completed and the login flow passed QA the previous day. The one remaining issue is that the export times out for large workspaces (over about fifty thousand rows), which Marcus plans to fix by moving the export to a background job.

They agreed to ship on Thursday if the export fix is in by Wednesday, and otherwise to slip the release by a week rather than ship it broken. Questions about notifying beta customers and updating the help article for the login page were raised but not settled.

## Decisions
- Ship on Thursday if the export fix lands by Wednesday; otherwise release the week after.
- Move the export to a background job to resolve the timeouts for large workspaces.

## Action Items
- [ ] Move the export to a background job and ping You when it is up for review [owner:: Them]
- [ ] Write the release note by Wednesday evening [owner:: You]
- [ ] Check with support on whether to tell beta customers about the new login screen before or after the release [owner:: You]

## Open Questions
- Should beta customers be told about the new login screen before or after the release?
- Who will update the help article for the login page, and when?
