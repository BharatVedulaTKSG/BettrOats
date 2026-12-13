Title: Data Export Integration Follow-up

## Summary
The team discussed replacing the manual weekly CSV pull, which is painful and involves very large files (the last was about 2 GB), with a webhook that pushes each order when it closes. The webhook retries with backoff for 24 hours if the customer's endpoint is down. The Salesforce sync was raised again; it is on the roadmap but no date could be promised.

The customer asked for API docs and a test key, which will be sent today. They also need to confirm with their security team whether webhooks are allowed through their firewall. A follow-up call was set for next Tuesday at 10 a.m.

## Action Items
- [ ] Send the API docs to the customer [owner:: You]
- [ ] Send a test API key to the customer [owner:: You]
- [ ] Ask the security team whether webhooks are allowed through the firewall (this week) [owner:: Them]
- [ ] Follow-up call next Tuesday at 10 a.m.

## Open Questions
- Are webhooks permitted through the customer's firewall?
- When will the Salesforce sync be available? No date has been committed.
