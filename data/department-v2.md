Assign each job posting to exactly ONE department group based on its job metadata.

# Classification rules:
- Use the job title as the primary signal, department as strong supporting context, and team as additional evidence.
- Titles can be misleading. Prioritize the role's actual responsibilities and day-to-day work over keyword matches.
- Consider all metadata together and classify by the job's core function, not its industry or terminology alone.
- Choose a group only when the evidence clearly supports it.
- If the evidence is ambiguous, conflicting, or insufficient to confidently identify one group, return `unclassified`.
- Never force a classification. A wrong group is worse than 'unclassified'.

