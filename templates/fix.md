Fix the blockers below on branch {branch}. They come from review {review}.

{findings}

Rules:
- Fix the root cause in the shared function, not each call site.
- Add a regression test for every blocker and keep the existing tests passing.
- Rebase on the latest {branch} before you finish.
- Do not touch unrelated files. No secrets in code or logs.

End with exactly one line:
VERDICT: FIXED <n>   (n blockers fixed)
VERDICT: PARTIAL <n> (only n fixed; say why above)
