---
name: prepare-release
description: >-
  Prepares a new listremo release: checks appVersion against v0.0.0 git tags,
  proposes a version bump if needed, builds and tests a release binary, updates
  CHANGELOG.md, and commits and tags after user approval. Use when the user
  asks to prepare, build, or cut a release.
---

# Prepare Release Skill

Prepares a versioned release of `listremo` using a `v<major>.<minor>.<patch>`
(`v0.0.0`) git tag.

## Step 1: Inspect Release State

```bash
rdmd --compiler=ldc2 \
  .agents/skills/prepare-release/scripts/check_release.d
```

- If `APP_VERSION` is not `MAJOR.MINOR.PATCH`, go to Step 2 to normalize it.
- If `TARGET_TAG_EXISTS` is `yes` or `APP_VERSION` is not greater than
  `LATEST_TAG`:
  - When `HEAD_AT_LATEST_TAG` is `yes` with no new commits or tracked changes,
    inform the user it is already released and stop.
  - Otherwise go to Step 2.
- Otherwise go to Step 3.

## Step 2: Propose Version Bump (If Needed)

1. Show `APP_VERSION`, `LATEST_TAG`, and commits since that tag.
2. Propose the next patch/minor (or a custom `MAJOR.MINOR.PATCH`) and wait for
   the user's choice.
3. Update `appVersion` in `source/orglistremo/app_version.d`.

## Step 3: Test and Build Release Binary

```bash
dub test --compiler=ldc2
dub build -b release --compiler=ldc2
./listremo help
```

Verify tests pass, the release build succeeds, and `./listremo help` prints
`listremo version <appVersion>` on the first line. Stop and report on failure.

## Step 4: Verify and Update `CHANGELOG.md`

1. Inspect `git log <LATEST_TAG>..HEAD --stat` (or `git log --stat` if none)
   plus any tracked changes.
2. Ensure `CHANGELOG.md` begins with `## <appVersion>` and accurately summarizes
   the changes; update it if missing or outdated (matching repo style).
3. Run the `check-line-length` skill on `CHANGELOG.md`.

## Step 5: Confirm, Commit, and Tag

1. Check `git status` and `git diff`.
2. Tell the user `./listremo` (version `<appVersion>`) is built and tested, and
   ask them to confirm it works and approve:
   - Committing the listed release files with a proposed commit message (or note
     that no commit is needed if there are no tracked changes).
   - Creating tag `v<appVersion>`.
3. Do **not** run `git commit`, `git tag`, or `git push` until approved.
4. Once approved:
   - Stage and commit only the intended release files (never unrelated untracked
     files), if any.
   - Run `git tag v<appVersion>` and verify with
     `git show --stat --oneline v<appVersion>`.
   - Leave `git push` / `git push --tags` to the user unless explicitly asked.
