# ADR-00NN — <the decision in one line, imperative>

- Status: proposed
- Pipeline: draft
- Date: <YYYY-MM-DD>
- Deciders: Nikolay (decision), Ada (recording)
- Task: docs/features/<slug>.md
- Network: none — no hostname, no certificate, no DNS change

## Context

What is true today that forces a decision: the constraint, the pain, the failure that prompted the
request. Facts from the repo and the cluster with paths, not adjectives. Quote the command whose
output proves the claim.

## Decision

One paragraph, imperative: "Use X for Y." Then the specifics — names, files, endpoints, where the
change lands. For a decision that is already running, continue with **How it is wired**: one bullet
per mechanism, each naming the file that implements it.

## Alternatives considered

| Option | Why not |
| --- | --- |
| … | … |

## Consequences

- Good: …
- Bad / cost: the price that is already being paid, named plainly.
- Reversible? How, and at what cost.
- Blast radius: what breaks if this is wrong, and who notices.

## Delivery

Filled in by Bugsy and Quinn, not by the author:

- PRs: #
- Verdict: <Quinn's PASS/FAIL, date, evidence pointer>
- Follow-ups: <what was deliberately left out>
