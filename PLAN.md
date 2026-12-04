# PLAN — agentic features, docs and chores (STD-99)

dev-standard builds itself agentically: every work type commits and pushes its own branch. A person
merges every PR and tags every release. The tag stays a person's step at every level: `copier update`
reads the tags, so a tagged version reaches every project with no further check.

The root guardrail files (`AGENTS.md`, `.claude/hooks/git-policy.sh`, `check.config`,
`tests/hooks/cases.tsv`) must equal what the template renders with the answers of this repository,
so the change is a template option first; a person applies the root copies as a patch.

## Rules for the build

The rules of `AGENTS.md` hold: a failing and a passing case per change, the writing rule, no AI
watermark. Commits use the scope `feat(STD-<n>)` once a person numbers the item; the branch is
`claude/agent-release-tag`.

## A. Copier question

1. `docs_level` (`ai-assist`, `agentic`; default `ai-assist`): the row "Docs, chore, refactor" of
   `AGENTS.md`. With `agentic`, `chore/` is an agent branch in `git-policy.sh` and `check.config`
   (`AGENT_BRANCH_RE`).
2. The default keeps every generated project as it is; `copier update` asks nothing and changes
   nothing.

## B. Tests

1. `template/tests/hooks/cases.tsv.jinja`: the `chore/` rows follow `docs_level` (the update branch
   is an agent branch when either level is agentic); a release tag and its push from `main` are
   blocked at every level.
2. `tests/template-tests.sh`: the root-equals-template cases compare against a project rendered with
   this repository's answers (`feature_level` and `docs_level` agentic), also `AGENT_BRANCH_RE`; the
   section `docs_level` checks `check.config`, `AGENTS.md` and `scripts/check hooks` at both levels,
   and that a signed tag on a ready `main` stays blocked.

## C. Release skill

`/release` hands the person `git tag -s v<version> -m "v<version>"` (signed, as `workflow.md`
says) and states why the tag stays with a person.

## D. Root of this repository (guardrail files: a person applies the patch)

`AGENTS.md` (features, docs and chores agentic; a person merges and tags), `.claude/hooks/git-policy.sh`
(the rendered copy), `check.config` (`AGENT_BRANCH_RE`), `tests/hooks/cases.tsv` (the rows of B.1).

## E. Finish

`CHANGELOG.md` section for the next minor version (a Copier question is a `feat`; the default changes
nothing, so no upgrade note), `TODO.md` row, `scripts/lint`, `scripts/check docs`,
`scripts/check hooks`, `tests/template-tests.sh`, `tests/update-tests.sh`.
