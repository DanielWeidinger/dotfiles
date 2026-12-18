#!/usr/bin/env bash
#
# Tests for skills-profile. Every test runs in a fresh temporary directory with
# its own HOME, SKILLS_HOME and XDG directories (all containing spaces), so
# the real agent configuration is never touched.
#
# Usage: skills-profile/test.sh [test-name...]
#        SKILLS_PROFILE=/path/to/skills-profile skills-profile/test.sh

set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SP=${SKILLS_PROFILE:-$HERE/../stow/.local/bin/skills-profile}
EXAMPLES="$HERE/examples/profiles"
SKILLS="code-review debugging react tailwind postgres docker terraform technical-writing"

ROOT=$(mktemp -d "${TMPDIR:-/tmp}/skills-profile-tests.XXXXXX")
trap 'rm -rf -- "$ROOT"' EXIT
unset NO_COLOR XDG_CONFIG_HOME XDG_STATE_HOME
PASSED=0
FAILED=0
CURRENT=""

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
fail() {
    printf '    FAIL: %s\n' "$1"
    FAILED=$((FAILED + 1))
    TEST_OK=0
}

# Fresh environment: temporary HOME, skill repository and git project.
setup() {
    local skill
    T="$ROOT/$CURRENT dir"
    mkdir -p "$T"
    export HOME="$T/home"
    export SKILLS_HOME="$HOME/agent skills"
    export XDG_CONFIG_HOME="$HOME/.config"
    export XDG_STATE_HOME="$HOME/.local/state"
    export GIT_CONFIG_NOSYSTEM=1
    mkdir -p "$SKILLS_HOME/profiles" "$SKILLS_HOME/skills"
    cp "$EXAMPLES"/*.yaml "$SKILLS_HOME/profiles/"
    for skill in $SKILLS; do
        mkdir -p "$SKILLS_HOME/skills/$skill"
        printf -- '---\nname: %s\ndescription: Test skill %s.\n---\nBody\n' "$skill" "$skill" \
            >"$SKILLS_HOME/skills/$skill/SKILL.md"
    done
    P="$T/my project"
    mkdir -p "$P/src/sub dir"
    git -C "$P" init -q
    cd "$P" || exit 1
}

# run ARGS...: runs skills-profile, sets OUT, ERR and RC.
run() {
    OUT=$("$SP" "$@" 2>"$ROOT/stderr")
    RC=$?
    ERR=$(cat "$ROOT/stderr")
}

expect_rc() {
    [ "$RC" -eq "$1" ] || fail "expected exit code $1, got $RC${ERR:+ (stderr: $ERR)}"
}

expect_out() {
    case $OUT in *"$1"*) ;; *) fail "stdout lacks '$1'. stdout was:$'\n'$OUT" ;; esac
}

expect_err() {
    case $ERR in *"$1"*) ;; *) fail "stderr lacks '$1'. stderr was: $ERR" ;; esac
}

# expect_link BASE SKILL: both agent directories link to the central skill.
expect_link() {
    local dir link
    for dir in .agents/skills .claude/skills; do
        link="$1/$dir/$2"
        if [ ! -L "$link" ]; then
            fail "missing link $link"
        elif [ "$(readlink "$link")" != "$SKILLS_HOME/skills/$2" ]; then
            fail "$link points to $(readlink "$link")"
        fi
    done
}

expect_no_link() {
    local dir
    for dir in .agents/skills .claude/skills; do
        if [ -L "$1/$dir/$2" ] || [ -e "$1/$dir/$2" ]; then
            fail "unexpected $1/$dir/$2"
        fi
    done
}

# expect_links BASE SKILL...: exactly these skills are linked under BASE.
expect_links() {
    local base=$1 expected actual dir
    shift
    expected=$(printf '%s\n' "$@" | sort)
    for dir in .agents/skills .claude/skills; do
        actual=$( (cd "$base/$dir" 2>/dev/null && find . -mindepth 1 -maxdepth 1) | sed 's|^\./||' | sort)
        [ "$actual" = "$expected" ] || fail "$dir contains [$(echo "$actual" | tr '\n' ' ')], expected [$(echo "$expected" | tr '\n' ' ')]"
    done
}

expect_file_has() {
    grep -qF -- "$2" "$1" 2>/dev/null || fail "$1 does not contain '$2'"
}

expect_missing() {
    if [ -e "$1" ] || [ -L "$1" ]; then fail "$1 should not exist"; fi
}

# A listing of everything below a directory, to detect any change.
snapshot() {
    (cd "$1" && find . -print | LC_ALL=C sort | while IFS= read -r f; do
        if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"; else printf '%s\n' "$f"; fi
    done)
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------
test_single_profile() {
    run use frontend
    expect_rc 0
    expect_out "Profiles:  frontend"
    expect_out "Inherited: base"
    expect_out "4 skills activated across 2 target directories."
    expect_links "$P" code-review debugging react tailwind
    expect_link "$P" react
    expect_file_has "$P/.skills.yaml" "- frontend"
    expect_file_has "$P/.skills.manifest" ".claude/skills/react"
}

test_multiple_profiles() {
    run use frontend backend
    expect_rc 0
    expect_links "$P" code-review debugging react tailwind postgres docker terraform
    expect_file_has "$P/.skills.yaml" "- backend"
}

test_nested_inheritance() {
    run show fullstack
    expect_rc 0
    expect_out "Inherited: base, frontend, backend"
    run use fullstack
    expect_rc 0
    expect_links "$P" code-review debugging react tailwind postgres docker
}

test_circular_dependency() {
    printf 'extends: [loop-b]\nskills: [react]\n' >"$SKILLS_HOME/profiles/loop-a.yaml"
    printf 'extends: [loop-a]\n' >"$SKILLS_HOME/profiles/loop-b.yaml"
    printf 'extends: [selfish]\n' >"$SKILLS_HOME/profiles/selfish.yaml"
    run use loop-a
    expect_rc 1
    expect_err "circular profile inheritance: loop-a -> loop-b -> loop-a"
    run use selfish
    expect_rc 1
    expect_err "circular"
    expect_missing "$P/.skills.yaml"
    expect_missing "$P/.claude"
}

test_duplicate_skills() {
    printf 'extends: [base, frontend]\nskills: [react, react, debugging]\n' >"$SKILLS_HOME/profiles/dupes.yaml"
    run show dupes
    expect_rc 0
    expect_out "Resolved skills (4)"
    run use dupes frontend base
    expect_rc 0
    expect_links "$P" code-review debugging react tailwind
    [ "$(grep -c 'react' "$P/.skills.manifest")" -eq 2 ] || fail "duplicate manifest entries"
}

test_profile_exclusions() {
    run use fullstack
    expect_no_link "$P" terraform
    # Union of independently resolved profiles: backend brings terraform back.
    run use fullstack backend
    expect_link "$P" terraform
}

test_enable_disable() {
    run use frontend
    run enable docker postgres
    expect_rc 0
    expect_out "(manual inclusion)"
    expect_link "$P" docker
    expect_link "$P" postgres
    run disable react
    expect_rc 0
    expect_no_link "$P" react
    expect_out "- react"
    expect_file_has "$P/.skills.yaml" "exclude:"
    # add/remove keep overrides
    run add backend
    expect_no_link "$P" react
    expect_link "$P" terraform
    run remove backend
    expect_no_link "$P" terraform
    expect_link "$P" docker
    # enable removes an exclusion, disable removes an inclusion
    run enable react
    expect_link "$P" react
    grep -q 'exclude' "$P/.skills.yaml" && fail "exclude list should be empty"
    run disable docker
    expect_no_link "$P" docker
    [ "$(yq '.include | contains(["docker"])' "$P/.skills.yaml")" = false ] || fail "docker still included"
    # explicit exclusion wins over inclusion when both are edited manually
    printf 'profiles: [base]\ninclude: [react]\nexclude: [react, debugging]\n' >"$P/.skills.yaml"
    run sync
    expect_links "$P" code-review
    run enable no-such-skill
    expect_rc 1
    expect_err "unknown skill 'no-such-skill'"
}

test_switching_profiles() {
    run use frontend
    run enable docker
    run use backend
    expect_rc 0
    expect_out "- react"
    expect_links "$P" code-review debugging postgres docker terraform
    grep -q include "$P/.skills.yaml" && fail "use should clear overrides"
    run remove backend
    expect_rc 0
    expect_out "No skills active"
    expect_links "$P"
    run remove backend
    expect_err "not active"
}

test_local_global_isolation() {
    run use base --global
    expect_rc 0
    expect_out "Scope:     global"
    expect_links "$HOME" code-review debugging
    expect_file_has "$XDG_CONFIG_HOME/skills-profile/config.yaml" "- base"
    run use frontend
    expect_links "$P" code-review debugging react tailwind
    expect_links "$HOME" code-review debugging
    run reset
    expect_rc 0
    expect_links "$P"
    expect_links "$HOME" code-review debugging
    run use devops
    run -g reset
    expect_rc 0
    expect_links "$HOME"
    expect_missing "$XDG_CONFIG_HOME/skills-profile/config.yaml"
    expect_links "$P" code-review debugging docker terraform technical-writing
}

test_unmanaged_files_and_symlinks() {
    mkdir -p "$P/.claude/skills/react" "$P/.agents/skills" "$T/elsewhere/tailwind"
    echo manual >"$P/.claude/skills/react/SKILL.md"
    ln -s "$T/elsewhere/tailwind" "$P/.agents/skills/tailwind"
    echo file >"$P/.agents/skills/debugging"
    mkdir -p "$P/.claude/skills/my-own-skill"
    run use frontend
    expect_rc 3
    expect_err "conflict: .claude/skills/react (existing directory)"
    expect_err "conflict: .agents/skills/tailwind (symlink to"
    expect_err "conflict: .agents/skills/debugging (existing file)"
    expect_file_has "$P/.claude/skills/react/SKILL.md" manual
    [ "$(readlink "$P/.agents/skills/tailwind")" = "$T/elsewhere/tailwind" ] || fail "foreign symlink changed"
    [ -L "$P/.claude/skills/tailwind" ] || fail "non-conflicting link not created"
    run status
    expect_out "conflict: .claude/skills/react"
    run reset
    expect_rc 0
    expect_file_has "$P/.claude/skills/react/SKILL.md" manual
    [ -L "$P/.agents/skills/tailwind" ] || fail "foreign symlink removed by reset"
    [ -f "$P/.agents/skills/debugging" ] || fail "file removed by reset"
    [ -d "$P/.claude/skills/my-own-skill" ] || fail "manual skill removed"
    expect_missing "$P/.claude/skills/tailwind"
    # A link someone else made that already points to the skill is kept but not owned.
    ln -s "$SKILLS_HOME/skills/react" "$P/.agents/skills/react"
    rm -r "$P/.claude/skills/react"
    run use frontend
    expect_rc 3
    run reset
    [ -L "$P/.agents/skills/react" ] || fail "unowned identical link removed"
}

test_modified_managed_link() {
    run use frontend
    rm "$P/.claude/skills/react"
    ln -s "$T" "$P/.claude/skills/react"
    run use backend
    expect_err ".claude/skills/react now points to"
    [ "$(readlink "$P/.claude/skills/react")" = "$T" ] || fail "modified link was changed"
    grep -q '.claude/skills/react' "$P/.skills.manifest" && fail "modified link still owned"
    run sync
    expect_rc 0
    [ -z "$ERR" ] || fail "second sync warned again: $ERR"
}

test_broken_managed_links() {
    run use frontend
    # Skill disappears from the repository: dangling managed link.
    mv "$SKILLS_HOME/skills/tailwind" "$T/tailwind.bak"
    run doctor
    expect_rc 1
    expect_out "broken managed link"
    run sync
    expect_rc 1
    expect_err "unknown skill 'tailwind'"
    run use base
    expect_rc 0
    expect_links "$P" code-review debugging
    # Repository moved: links are re-targeted on sync.
    mv "$T/tailwind.bak" "$SKILLS_HOME/skills/tailwind"
    run use frontend
    mv "$SKILLS_HOME" "$T/moved skills"
    export SKILLS_HOME="$T/moved skills"
    run sync
    expect_rc 0
    expect_link "$P" react
    # Managed link deleted by hand: sync repairs it.
    rm "$P/.claude/skills/react"
    run status
    expect_out "missing: .claude/skills/react"
    run sync
    expect_link "$P" react
}

test_missing_skills() {
    printf 'skills: [react, ghost]\n' >"$SKILLS_HOME/profiles/ghostly.yaml"
    run use ghostly
    expect_rc 1
    expect_err "unknown skill 'ghost' in profile 'ghostly'"
    mkdir "$SKILLS_HOME/skills/empty"
    printf 'skills: [empty]\n' >"$SKILLS_HOME/profiles/hollow.yaml"
    run use hollow
    expect_rc 1
    expect_err "has no SKILL.md"
    run use no-such-profile
    expect_rc 1
    expect_err "unknown profile 'no-such-profile'"
    expect_missing "$P/.skills.yaml"
    expect_missing "$P/.agents"
}

test_invalid_yaml() {
    run use frontend
    local before
    before=$(snapshot "$P")
    printf 'skills: [react\n' >"$SKILLS_HOME/profiles/broken.yaml"
    run add broken
    expect_rc 1
    expect_err "invalid YAML"
    printf 'skills: react\n' >"$SKILLS_HOME/profiles/scalar.yaml"
    run add scalar
    expect_err "'skills' must be a list"
    printf 'skill:\n  - react\n' >"$SKILLS_HOME/profiles/typo.yaml"
    run add typo
    expect_err "unknown key 'skill'"
    printf 'skills:\n  - ../../etc\n' >"$SKILLS_HOME/profiles/traversal.yaml"
    run add traversal
    expect_err "invalid name '../../etc'"
    # shellcheck disable=SC2016 # the command substitution must stay literal
    printf 'skills:\n  - "$(touch %s/pwned)"\n' "$T" >"$SKILLS_HOME/profiles/inject.yaml"
    run add inject
    expect_rc 1
    expect_missing "$T/pwned"
    printf 'name: other\n' >"$SKILLS_HOME/profiles/renamed.yaml"
    run add renamed
    expect_err "does not match"
    run use ../profiles/base
    expect_rc 1
    expect_err "invalid profile name"
    [ "$(snapshot "$P")" = "$before" ] || fail "failed commands changed the project"
    printf 'profiles: [frontend\n' >"$P/.skills.yaml"
    run sync
    expect_rc 1
    expect_err "invalid YAML"
    run status
    expect_rc 1
    run reset
    expect_rc 0
    expect_links "$P"
}

test_repeated_sync() {
    run use frontend
    run enable docker
    local inode_cfg inode_manifest
    inode_cfg=$(ls -i "$P/.skills.yaml")
    inode_manifest=$(ls -i "$P/.skills.manifest")
    before=$(snapshot "$P")
    run sync
    expect_rc 0
    expect_out "Up to date: 5 skills active"
    run sync
    run enable docker
    run use frontend --dry-run
    [ "$(snapshot "$P")" = "$before" ] || fail "sync changed files"
    [ "$(ls -i "$P/.skills.yaml")" = "$inode_cfg" ] || fail "config rewritten without changes"
    [ "$(ls -i "$P/.skills.manifest")" = "$inode_manifest" ] || fail "manifest rewritten without changes"
}

test_manual_config_edit() {
    printf '# my selection\nprofiles:\n  - devops # infra work\ninclude: [react]\n' >"$P/.skills.yaml"
    run sync
    expect_rc 0
    expect_links "$P" code-review debugging docker terraform technical-writing react
    run enable postgres
    expect_file_has "$P/.skills.yaml" "# my selection"
}

test_dry_run() {
    local before
    before=$(snapshot "$T")
    run use fullstack --dry-run
    expect_rc 0
    expect_out "Dry run"
    run -n -g use base
    run -n enable docker
    [ "$(snapshot "$T")" = "$before" ] || fail "dry run changed files"
    run use frontend
    before=$(snapshot "$T")
    run reset -n
    expect_out "Dry run"
    run use backend -n -v
    expect_out "would link .claude/skills/postgres"
    expect_out "would remove .claude/skills/react"
    [ "$(snapshot "$T")" = "$before" ] || fail "dry run changed files"
}

test_reset() {
    local skill
    mkdir -p "$P/.claude/skills/handmade"
    run use frontend
    run enable docker
    run reset
    expect_rc 0
    expect_out "- react"
    for skill in code-review debugging react tailwind docker; do expect_no_link "$P" "$skill"; done
    [ -d "$P/.claude/skills/handmade" ] || fail "reset removed a manual skill"
    expect_missing "$P/.skills.yaml"
    expect_missing "$P/.skills.manifest"
    run reset
    expect_rc 0
}

test_subdirectory() {
    cd "$P/src/sub dir" || return
    run use base
    expect_rc 0
    expect_out "Project:   $P"
    expect_links "$P" code-review debugging
    expect_missing "$P/src/sub dir/.claude"
    run status
    expect_out "✓ debugging"
}

test_outside_git_and_home_guard() {
    mkdir -p "$T/plain dir"
    cd "$T/plain dir" || return
    run use base
    expect_rc 0
    expect_links "$T/plain dir" code-review debugging
    cd "$HOME" || return
    run use base
    expect_rc 1
    expect_err "home directory"
}

test_invalid_manifest_entries() {
    run use base
    printf '../../outside\t/tmp/x\n.claude/skills/fake\trelative\n' >>"$P/.skills.manifest"
    run sync
    expect_rc 0
    expect_err "ignoring invalid entry"
    run sync
    [ -z "$ERR" ] || fail "invalid entries were kept: $ERR"
}

test_cli() {
    run help
    expect_rc 0
    expect_out "Usage: skills-profile"
    run --help use
    expect_out "Usage: skills-profile"
    run frobnicate
    expect_rc 2
    run use
    expect_rc 2
    run list --bogus
    expect_rc 2
    run list
    expect_out "fullstack"
    run skills
    expect_out "Test skill react."
    run status
    expect_out "No active selection"
    case $OUT$ERR in *$'\033'*) fail "colors in non-interactive output" ;; esac
}

test_doctor() {
    run doctor
    expect_rc 0
    expect_out "No problems found"
    run use frontend
    run doctor
    expect_rc 0
    rm "$P/.agents/skills/react"
    printf 'extends: [nope]\n' >"$SKILLS_HOME/profiles/orphan.yaml"
    rm "$SKILLS_HOME/skills/docker/SKILL.md"
    run doctor
    expect_rc 1
    expect_out "missing link"
    expect_out "unknown profile 'nope'"
    expect_out "skills/docker: missing SKILL.md"
}

test_missing_repository() {
    export SKILLS_HOME="$T/nowhere"
    run list
    expect_rc 1
    expect_err "skill repository not found"
}

TESTS="single_profile multiple_profiles nested_inheritance circular_dependency
duplicate_skills profile_exclusions enable_disable switching_profiles
local_global_isolation unmanaged_files_and_symlinks modified_managed_link
broken_managed_links missing_skills invalid_yaml repeated_sync manual_config_edit
dry_run reset subdirectory outside_git_and_home_guard invalid_manifest_entries
cli doctor missing_repository"

[ -x "$SP" ] || { echo "skills-profile not found at $SP" >&2; exit 1; }
# shellcheck disable=SC2086 # split the test list on whitespace
[ "$#" -gt 0 ] || set -- $TESTS
for CURRENT in "$@"; do
    TEST_OK=1
    setup
    "test_$CURRENT"
    if [ "$TEST_OK" -eq 1 ]; then
        PASSED=$((PASSED + 1))
        printf 'ok   %s\n' "$CURRENT"
    else
        printf 'FAIL %s\n' "$CURRENT"
    fi
done
printf '\n%s passed, %s failed assertions\n' "$PASSED" "$FAILED"
[ "$FAILED" -eq 0 ]
