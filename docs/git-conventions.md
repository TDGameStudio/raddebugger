# Git Commit Conventions

## Format

```
<type>: <subject>
```

### Types
- `feat` — new feature
- `fix` — bug fix
- `refactor` — code change that neither fixes a bug nor adds a feature
- `docs` — documentation only
- `test` — adding or correcting tests
- `chore` — build process, CI, tooling changes

### Rules
- Subject line: imperative mood, lowercase, no period, max 72 chars
- Body (optional): explain *why*, not *what*, wrap at 72 chars
- One logical change per commit

### Examples
```
feat: add --cli mode for headless debugger operation
fix: prevent crash when IPC shared memory allocation fails
docs: add git commit conventions
```
