# Decisions

A running log of decisions made on this project, newest first.

## 2027-01-01 — Real data never enters this repository
- **Decision:** This repo holds code and schema structure only. Real statements, account numbers, and the pseudonym-mapping file live only on the local Mac, never in git.
- **Why:** linaran-v3 was made public mid-project without this rule settled first; v4 starts with it enforced by .gitignore from commit #1.

## 2027-01-01 — Negative cash balance modeled as a Lombard/margin loan
- **Decision:** A brokerage account's negative cash balance is recorded as real margin debt (loan_facilities/loan_balances), not just negative cash.
- **Why:** The schema has dedicated tables built exactly for this; the account's sustained deep-negative balance matches genuine leverage use, not idle float.

## 2027-01-01 — Identities are pseudonymized before storage
- **Decision:** Real names, institutions, and account numbers are replaced with pseudonyms before any row is written to a database that could ever be exposed. The real-to-pseudonym map lives only on the Mac.
- **Why:** Makes the actual financial data safe to operate on even under a public-repo/public-hosting model, without relying on access control alone.
