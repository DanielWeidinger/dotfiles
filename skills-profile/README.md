# skills-profile

`skills-profile` turns on AI agent skills from one central repository. You pick
them through composable YAML profiles. Each selected skill directory is linked on
its own into the discovery directories of Claude Code, OpenAI Codex, Google
Antigravity and other agents that use the same layout. Skills are never copied.

- Script: [`stow/.local/bin/skills-profile`](../stow/.local/bin/skills-profile)
- Tests: [`test.sh`](test.sh)
- Example profiles: [`examples/profiles/`](examples/profiles)

## Installation

The script lives in this repository's stow package. `~/.local/bin` already
links to `stow/.local/bin`, so it is on `PATH` as soon as the dotfiles are
installed.

Dependencies:

| Tool | Required | Notes |
| ---- | -------- | ----- |
| bash ≥ 3.2 | yes | The macOS system bash works. Tested with 3.2.57 and 5.3. |
| [yq v4](https://github.com/mikefarah/yq) (Mike Farah) | yes | `pacman -S go-yq` · `brew install yq`. The Python `yq` wrapper is rejected. |
| git | no | Finds the project root. Without git, the current directory is used. |

Create the central repository. It is a plain directory that you version
yourself and that does not depend on this script:

```
~/agent-skills/              # override with SKILLS_HOME
├── skills/
│   ├── code-review/SKILL.md
│   ├── react/SKILL.md
│   └── ...
└── profiles/
    ├── base.yaml
    └── ...
```

```sh
mkdir -p ~/agent-skills/skills ~/agent-skills/profiles
cp ~/.dotfiles/skills-profile/examples/profiles/*.yaml ~/agent-skills/profiles/
skills-profile doctor
```

## Profiles

```yaml
# profiles/fullstack.yaml
name: fullstack            # optional; must match the file name
description: Full-stack development
extends:                   # any number of parents, resolved recursively
  - frontend
  - backend
skills:
  - docker
exclude:                   # applied after merging parents and own skills
  - terraform
```

- A profile resolves its parents first, then adds its own `skills`, then removes
  its `exclude` entries. Duplicates are removed and the first occurrence keeps
  its place.
- When several profiles are active, each one is resolved on its own and the
  results are merged (a union). So `use fullstack devops` still activates
  `terraform`, because `devops` brings it in.
- Names may contain letters, digits, `.`, `_` and `-`, and must start with a
  letter or digit. Paths, `..`, unknown keys and anything that is not a list of
  names are rejected.
- Circular inheritance and missing skills are reported before anything changes.
  Every skill must be a directory with a `SKILL.md`.
- YAML is only read through `yq`. Its content is never evaluated as shell code.

## Commands

```sh
skills-profile list                    # profiles with descriptions
skills-profile skills                  # skills with their SKILL.md description
skills-profile show fullstack          # profile details and resolved skills

skills-profile use frontend backend    # replace the selection, clear overrides
skills-profile add devops              # add profiles, keep overrides
skills-profile remove devops           # remove profiles, keep overrides
skills-profile enable docker postgres  # add to include, remove from exclude
skills-profile disable react           # add to exclude, remove from include

skills-profile status                  # selection plus missing/conflicting/stale links
skills-profile sync                    # apply the config file, repair managed links
skills-profile reset                   # remove managed links, delete the config file
skills-profile doctor                  # validate repository, config and links
```

Options can go before or after the command:
`-g/--global`, `-n/--dry-run`, `-v/--verbose`, `-h/--help`.

Exit codes: `0` success, `1` error (invalid configuration, failed operation or
`doctor` found problems), `2` usage error, `3` finished but some conflicting
paths were left untouched.

Colors are used only when the output is a terminal and `NO_COLOR` is not set.

## Scopes and agent directories

| Scope | Selected by | Config (editable) | Ownership manifest (generated) | Link directories |
| ----- | ----------- | ----------------- | ------------------------------ | ---------------- |
| local | default | `<root>/.skills.yaml` | `<root>/.skills.manifest` | `<root>/.agents/skills`, `<root>/.claude/skills` |
| global | `--global` | `${XDG_CONFIG_HOME:-~/.config}/skills-profile/config.yaml` | `${XDG_STATE_HOME:-~/.local/state}/skills-profile/global.manifest` | `~/.agents/skills`, `~/.claude/skills` |

`<root>` is the git repository root, or the current directory outside git. A
local command at `$HOME` is refused, because its links would mix with the
global ones.

These directories were checked against the official documentation in December 2026:

- **Claude Code** reads `.claude/skills/` and `~/.claude/skills/`. Its docs say a
  skill entry may be a symlink to a directory elsewhere.
- **Codex** reads `.agents/skills/` (from the working directory up to the repo
  root) and `~/.agents/skills/`. It follows symlinked skill folders.
- **Antigravity** reads `<workspace>/.agents/skills/` and `~/.agents/skills/`.
  It also reads `~/.gemini/config/skills/`, which this script does not manage.
  Its docs do not mention symlinks.

To add another agent, add its directory to `LOCAL_TARGET_DIRS` /
`GLOBAL_TARGET_DIRS` near the top of the script.

The local and global scopes are completely separate. Each has its own config and
manifest, and a command only touches the links of its own scope. Agents load
global and project skills side by side in their own way. **A local `disable`
cannot hide a skill that is installed globally.** To remove it everywhere, also
run `skills-profile disable <skill> --global`.

## Configuration file

```yaml
profiles:
  - frontend
  - backend
include:
  - docker
exclude:
  - terraform
```

This file is the source of truth. You can edit it by hand and then run
`skills-profile sync`. The resulting selection is
`(union of resolved profiles + include) − exclude`, so an explicit exclusion
always wins. Commands update the file with `yq`, which keeps your comments. A
file whose content does not change is not rewritten, and a config file that is
a symlink (for example one managed by stow) is written through, so the link
stays.

## Safety model

- Only individual skill symlinks are created, each with an absolute target like
  `.claude/skills/react -> ~/agent-skills/skills/react`.
- Each link created is recorded in the scope's manifest. A link is removed or
  re-targeted only if it is recorded and still points to the recorded target.
- Real directories, regular files and symlinks that the script did not create
  are never changed. They are reported as conflicts (exit code `3`) while the
  other links are still applied. A symlink you made yourself that already points
  to the right skill is accepted, but not owned: `reset` leaves it alone.
- A managed link that someone retargeted or replaced is left in place and
  dropped from the manifest, with a warning.
- Dangling managed links, for example after a skill was deleted, are removed
  safely. If `SKILLS_HOME` moved, `sync` re-targets the managed links.
- The full selection is validated (YAML, names, inheritance, `SKILL.md`) before
  anything is written. Files are written atomically. `--dry-run` writes nothing
  at all, not even directories.
- Only single symlinks and the scope's own config and manifest are deleted. The
  script never deletes recursively, never deletes directories, and never edits
  `.gitignore` or shell startup files.
- Entries in the manifest are only parsed, never evaluated. Entries with
  absolute paths or `..` are ignored.

## Common workflows

```sh
# New project
cd ~/projects/my-app
skills-profile use frontend
skills-profile enable postgres

# Switch the project to another stack
skills-profile use backend          # also clears include/exclude

# Personal defaults for every project
skills-profile use base --global

# Preview, then apply a hand-edited selection
$EDITOR .skills.yaml
skills-profile sync --dry-run --verbose
skills-profile sync

# After adding or renaming skills in ~/agent-skills
skills-profile doctor && skills-profile sync

# Undo everything in this project
skills-profile reset
```

## Recommended .gitignore entries

The links use absolute paths into your own home directory, so they usually
should not be committed. The script never changes `.gitignore`; add what fits:

```gitignore
# skills-profile: generated ownership manifest
.skills.manifest
# skills-profile: machine-specific skill links (keep manually committed skills
# by un-ignoring them, e.g. !.claude/skills/my-team-skill/)
.agents/skills/
.claude/skills/
# Optional: keep the selection private too
# .skills.yaml
```

Commit `.skills.yaml` if collaborators share the same central repository layout.
Then `skills-profile sync` recreates the links on their machine.

## Assumptions

- Profiles use the `.yaml` extension. `doctor` warns about `.yml` files.
- `reset` deletes the scope's config file and manifest, but leaves the empty
  `.agents/skills` and `.claude/skills` directories in place.
- The script never takes ownership of links it did not create, even when they
  already point at the right skill. If the manifest is lost, you remove the old
  links by hand (`status` and `doctor` still show them).
- Skill and profile names must match `^[A-Za-z0-9][A-Za-z0-9._-]*$`.

## Tests

```sh
skills-profile/test.sh                 # all tests
skills-profile/test.sh dry_run reset   # selected tests
```

The tests run in throwaway directories whose paths contain spaces, each with its
own `HOME`, `SKILLS_HOME` and XDG directories. They need `yq` and `git` on
`PATH`. To check Bash 3.2 compatibility:

```sh
docker run --rm -v "$PWD:/dotfiles:ro" -v "$(command -v yq):/usr/local/bin/yq:ro" \
  bash:3.2 sh -c 'apk add -q git && bash /dotfiles/skills-profile/test.sh'
```
