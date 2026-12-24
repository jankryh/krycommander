# ADR 0005 — AI boundary

Status: accepted

## Decision
- AI is off by default; with it off, no network request is ever made.
- One minimal tool loop in Core supports two request shapes: OpenAI-compatible
  `/chat/completions` and Anthropic `/v1/messages`. Transport is a protocol (`URLSession` in prod,
  stub in tests). No SDKs, no MCP, no retries, no fallback models.
- API key lives only in the Keychain (generic password `KryCommander AI`); Core receives it per call.
- Tools are read-only (`list_directory`, `glob`, `grep`, `read_file`) and confined to explicitly
  approved roots; credential paths are excluded; limits per segment (10 calls, 2 min).
- The only path to a change is `propose_changes` → local `ProposalValidator` → user review
  (trash unchecked) → steps run through the normal planner with stop-on-conflict, journaled
  with a shared batch id, undoable per step or batch.

## Rejected
Agent SDKs (dependency, opaque), model-executed shell or write tools, Azure-specific identity flows.
