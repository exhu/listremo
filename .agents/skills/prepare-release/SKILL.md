---
name: prepare-release
description: >-
  Prepares a new listremo release: verifies appVersion against v0.0.0 git tags,
  proposes a version bump when commits exist on an already-released version,
  builds and tests a release binary, confirms it works with the user, verifies
  or updates CHANGELOG.md, and commits and tags after user approval. Use when
  the user asks to prepare, build, or cut a release.
---

# Prepare Release Skill

Guides the agent through preparing a versioned release of `listremo` using a
`v<major>.<minor>.<patch>` (`v0.0.0`) git tag.

## Step 1: Inspect Release State

Run the D helper script via `rdmd`:

```bash
rdmd --compiler=ldc2 \
  .agents/skills/prepare-release/scripts/check_release.d
```

The script reads `source/orglistremo/app_version.d`, `CHANGELOG.md`, and git
metadata, then prints a structured report and exits with:

- `0` (`READY`): No `v0.0.0` tag matches `appVersion`, and `appVersion` is
  greater than the latest release tag. Proceed to Step 3.
- `2` (`NEEDS_VERSION_BUMP`): There are commits or tracked changes since the
  previous release tag, and `appVersion` already has a tag or is not
  incremented past the latest release tag. Proceed to Step 2.
- `3` (`ALREADY_RELEASED`): `HEAD` is already tagged for `appVersion` with no
  new commits or tracked modifications. Inform the user and stop.
- `4` (`INVALID_VERSION_FORMAT`): `appVersion` does not follow
  `MAJOR.MINOR.PATCH` (`0.0.0`). Proceed to Step 2 to normalize it.
- `1`: Unexpected error (missing file or git failure). Report the error and
  stop.

## Step 2: Propose Version Increment (If Needed)

When status is `NEEDS_VERSION_BUMP` or `INVALID_VERSION_FORMAT`:

1. Show the user the current `appVersion`, latest release tag, and commits
   since that tag.
2. Propose incrementing `appVersion` using the script's `SUGGESTED_PATCH` and
   `SUGGESTED_MINOR` values (or ask the user for a custom `MAJOR.MINOR.PATCH`
   version).
3. Wait for the user's choice.
4. Update `appVersion` in `source/orglistremo/app_version.d`.
5. Re-run `check_release.d` and verify `STATUS: READY` before continuing.

## Step 3: Test and Build Release Binary

Run the unit tests and build the release binary with `ldc2`:

```bash
dub test --compiler=ldc2
dub build -b release --compiler=ldc2
./listremo help
```

Verify that:
- All unit tests pass.
- The release build succeeds without errors.
- `./listremo help` prints `listremo version <appVersion>` on the first line.

If any command fails, stop and report the failure to the user.

## Step 4: Confirm Release Build Works

Tell the user the release binary `./listremo` (version `<appVersion>`) is
built and tested, and ask them to verify and confirm it works as expected.

Do **not** modify `CHANGELOG.md`, commit, or create any git tag until the user
confirms the release build works.

## Step 5: Verify and Update `CHANGELOG.md`

After the user confirms the build works:

1. Inspect commits since the previous release tag (and any uncommitted tracked
   changes):
   ```bash
   git log <latest_release_tag>..HEAD --stat
   ```
   (If there is no previous release tag, inspect `git log --stat`.)
2. Read `CHANGELOG.md` and check that:
   - A `## <appVersion>` heading exists at the top of `CHANGELOG.md`.
   - The entries since the previous release tag accurately and concisely cover
     the actual code changes (no missing or outdated items).
3. If `CHANGELOG.md` is missing the section or is outdated, update it to match
   the existing style and keep lines at 80 columns max.
4. Verify line lengths in `CHANGELOG.md`:
   ```bash
   rdmd --compiler=ldc2 \
     .agents/skills/check-line-length/scripts/check_line_length.d \
     CHANGELOG.md
   ```

## Step 6: Commit and Tag (With User Approval)

1. Review pending changes with `git status` and `git diff`.
2. Present to the user:
   - Any modified release files to commit (e.g., `CHANGELOG.md`,
     `source/orglistremo/app_version.d`) and the proposed commit message, or
     note that no commit is needed if the working tree has no tracked changes.
   - The exact git tag to create: `v<appVersion>`.
3. Ask the user for explicit permission to commit (if needed) and tag.
4. Do **not** run `git commit`, `git tag`, or `git push` until the user
   approves.
5. Once approved:
   - If there are tracked release changes, stage only the intended files (never
     stage unrelated untracked files) and commit them.
   - Create the tag matching `v0.0.0`:
     ```bash
     git tag v<appVersion>
     ```
   - Verify the tag points to `HEAD`:
     ```bash
     git show --stat --oneline v<appVersion>
     ```
   - Leave `git push` / `git push --tags` to the user unless explicitly asked.
