# Releasing dev-standard

A release is a tag `vX.Y.Z` on `main`. Projects read the tags: `copier update` and
`scripts/update-standard` go from the tag in `.copier-answers.yml` to a newer one.

## Versioning

Semantic Versioning for the standard. These changes are **breaking** (minor while the major version
is 0, major afterwards):

- a standard file or a variable of `check.config` is renamed or removed;
- a check becomes required (a new CI job in the required set, a new label);
- a manual step becomes necessary (a new tool to install, a setting to apply).

Each breaking change ships a Copier migration (`_migrations` in `copier.yml`, script in
`migrations/`) or an **Upgrade notes** entry in `CHANGELOG.md`. `tests/update-tests.sh` fails when
a release has neither. New checks, files and options that need no action are minor; fixes are patch.

## Steps

This repository has one long-lived branch, `main`; every change reaches it through a PR.

1. The release commit `chore(release): vX.Y.Z` goes on a branch with a PR into `main`: a branch
   `release/vX.Y.Z` from `main`, or the branch of the last PR of the release. The version comes
   from `scripts/next-version`.
2. In `CHANGELOG.md`, rename the top section to `## vX.Y.Z` with Added, Changed, Fixed and
   **Upgrade notes** (write `None.` when there is nothing to do). The notes name every renamed or
   removed standard file, every new label or required check, every new tool and every manual step.
3. Run `tests/update-tests.sh` (CI job `update-test` does the same): projects of the previous
   release and of v0.1.0 update to the candidate without conflicts.
4. A person reviews and merges the PR, then tags `main` with a signed tag and pushes it:

   ```bash
   git fetch origin && git switch main && git pull
   git tag -s vX.Y.Z -m "vX.Y.Z" && git push origin vX.Y.Z
   ```

   `git tag -s` signs with the key of `user.signingkey` (an SSH key with `gpg.format ssh`); GitHub
   shows the tag as verified when it knows that key as a signing key. Set-up: the section "Signed
   commits and tags" of the template's
   [`workflow.md`](../template/docs/process/workflow.md.jinja).
5. The workflow `release.yml` publishes the GitHub release with the CHANGELOG section.

Changes to guardrail files of this repository (`.guardrails`) carry the label `guardrail-change`,
set by the maintainer.

## What the update test needs

The update from a release before v0.3.0 uses the documented first jump (`copier update --skip-tasks`,
then `scripts/post-update`). A plain update from v0.2.0 fails on GitHub runners (bash 5.3) and passes
in older containers (bash 5.2): bash 5.3 treats `cd ""` as an error, and the old `scripts/update-rules`
runs it in Copier's temporary copy, which has no git repository. The test shows that case with a
`BASH_ENV` file that gives bash 5.2 the 5.3 behaviour, so it fails the same way everywhere.

The previous release and v0.1.0 must exist as tags. `tests/update-tests.sh` clones this repository,
commits the working tree in the clone and tags that commit with the version of the top
`CHANGELOG.md` section, so the real repository gets no tag from the test.
