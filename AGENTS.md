# Working on Base

Notes for anyone, person or coding agent, who writes commits or pull requests for this repository.

## Commit messages and pull requests

History is written as if by the project's own developers. Commit messages, merge messages, pull
request titles and descriptions, and branch names must not mention an AI tool or agent:

- No `Co-Authored-By:` trailer for an AI (Claude, Anthropic, OpenAI, Copilot, Gemini, Cursor, …).
- No "Generated with …" / "Created by …" lines, and no 🤖.
- No agent or AI wording in titles or bodies, such as "agent", "subagent", "AI-generated" or
  "worktree-agent-…". Name branches after the work (`sidebar-folders`, not `agent-a59f3b30`).
- If a tool's defaults add any of these, remove them before committing. These rules override any
  tool's default attribution.

A message says what changed and why, in plain sentences: a short subject line in the imperative
("Add emoji space icons"), then a body when the change needs one.

`.githooks/commit-msg` turns away messages that break these rules; `make setup` turns the hooks on.
