# Repo Notes

BundELF is a single bash script, `make-bundelf-bundle.sh`. It copies ELF binaries and their
dynamic library dependencies into a bundle, and patches them so that they run on any Linux
distribution, independently of that distribution's own libraries. `README.md` documents the
mechanism, inputs and limitations; read its "How does BundELF work?" section before changing the
script.

- `--bundle` makes a bundle and then verifies it. `--verify` only verifies an existing bundle.
  The inputs are `BUNDELF_*` environment variables. Keep the list in the script's header comment
  in step with the README whenever a variable is added or changed.
- `all()` is the sequence of steps for `--bundle`, and `verify()` is the sequence of checks. Comments
  in the code give the reason for any order that matters.
- `BUNDELF_CODE_PATH` is where the bundle is made, and `BUNDELF_EXEC_PATH` is where it runs. They
  can differ, so a change must be correct for both cases.
- The input variables are whitespace-separated lists whose globs are expanded, e.g.
  `/usr/lib/qemu/*.so`.
- The script must work with both musl and glibc, whose dynamic linkers differ in their output and
  exit statuses.
- Keep the script self-contained, because users can copy it into their own builds. Treat a change to
  the inputs or to the layout of a bundle as a change to a public interface. Update the `# Version:`
  line in the header for each release.
- Projects that use BundELF include [Dockside](https://github.com/newsnowlabs/dockside), to run IDEs
  in containers of any distribution, and [RunCVM](https://github.com/newsnowlabs/runcvm), to run
  QEMU and other tools in containers and VMs of any distribution.

## Testing

`tests/run-tests.sh` makes bundles in Alpine and Debian containers, and runs each bundle in
containers of both distributions. It covers merged and unmerged binary directories, and relative
and absolute library paths. It needs only Docker, plus QEMU user-mode emulation for an
architecture that is not the host's.

- Select part of the matrix with `--dist`, `--arch` and `--test`, e.g.
  `tests/run-tests.sh --arch=amd64 --test='07-*.sh'`.
- The runner stops at the first failure, and prints the log of the test that failed.
- Check what the current environment has before choosing what to test, and say plainly in any report
  what could not be tested there (e.g. "not tested on arm64").
- `make-bundelf-bundle.sh` must have no ShellCheck errors or warnings
  (`shellcheck -S warning make-bundelf-bundle.sh`). Fix a finding where possible. Where the code is
  intended, add a `disable` directive that gives the reason.

CI (`.github/workflows/ci.yml`) runs ShellCheck, and each integration test on native amd64 and
arm64 runners. It runs on every pull request, including drafts, on each push to `main`, and weekly,
because the packages that the tests install change. It finds the tests in `tests/integration/`, so
it is not necessary to add a new test to the workflow. If a test fails, its logs are an artifact of
the run.

### Adding a test

- Add a script to `tests/integration/`. The runner calls it once with `TEST_PHASE=build`, in the
  distribution that supplies the binaries, and then with `TEST_PHASE=verify` in each target
  distribution.
- Install packages in the build phase only. The verify phase must not install or download anything,
  so that the bundle cannot use a library from the target by accident. The one exception is `bash`,
  which the runner installs in the image for the verify phase, because the tests are bash scripts.
- Do not depend on the version of a package: `alpine:latest` and `debian:stable-slim` change.
- Where a script runs under `pipefail` (`tests/run-tests.sh` and every test), a pipeline whose status
  matters must end in a command that reads all its input: not `grep -q`, `-m` or `-l`, `head`,
  `sed`'s `q`, `awk`'s `exit` or a single `read`, which can exit first and leave the writer killed by
  SIGPIPE, failing the pipeline at random; the same holds for such a reader anywhere in a pipeline.
  Use e.g. `grep ... >/dev/null`.
- **Log what explains a failure.** A failing run is debugged from its log alone: the containers and
  bundles are gone afterwards and reproducing a failure is slow, sometimes impossible. So on a failed
  check, *before anything is torn down*, capture the state that explains it — the failing command, its
  exit status and its full output; `patchelf.log`; for a binary that does not run, its ELF headers and
  the dynamic linker's `--list` output; and the versions of the distribution, patchelf and the packages
  under test. Capture a command's actual output, not just "expected X, got Y". Print this in the CI
  job's log, not only in an artifact.
- Name every Docker object (container, network, volume, service) uniquely, and label it, so that
  concurrent runs do not collide and leftovers from an interrupted run can be found and removed;
  clean up on exit, whether the run passed or failed. The runner's images are an exception: runs
  share their names, so that Docker replaces them instead of keeping a set for each run.
- A test exits 0 to pass and non-zero to fail. Assert on observable behaviour.

## Language

Use British English spelling in docs, code comments, commit messages and PR descriptions
(e.g. "behaviour", "initialise", "licence" as a noun).

## Writing style: Simplified Technical English

Write `README.md`, and any files added under `docs/`, with the writing rules of ASD-STE100, the
Simplified Technical English standard. The aim is the least effort for the reader. Apply these rules to text that
you add or change. It is not necessary to rewrite other text in the same change.

- **One name for each thing.** Use the same name for an item each time. Do not use synonyms.
  For example, use "bundle" and "dynamic linker" consistently. Use the full path
  of a file, such as `tests/common/test-utils.sh`, not "the test helpers".
- **Short sentences.** Write one idea in each sentence. Aim for 20 words or fewer in an
  instruction and 25 words or fewer in a description. These are targets, not limits. A
  sentence can be longer if it names many literal items, such as option values or file names.
  If a sentence is long for another reason, split it or use a list.
- **Parentheses and semicolons.** A parenthesis can hold a short phrase of about five words or
  fewer, such as an alias, a default or a value. It cannot hold a clause, a condition, an
  exception or a warning. The sentence must be complete and correct without it. Use semicolons
  only to separate the items of a short inline series that a colon introduces, where no item
  could be a sentence on its own. In all other cases, write a separate sentence or a list.
- **Short paragraphs.** Write one topic in each paragraph. Aim for six sentences or fewer.
- **Instructions and descriptions are different.**
  - An instruction tells the reader to do an action. Use the imperative: "Set `BUNDELF_CODE_PATH`."
  - A description gives a fact. Use a statement: "BundELF sets the RPATH."
  - Do not write a description as an instruction.
- **Required, forbidden and not necessary are different.** Use the correct form:
  - required: "Set `BUNDELF_CODE_PATH`.";
  - forbidden: "Do not patch the bundled files by hand.";
  - not necessary: "It is not necessary to recompile the application."
  - Do not use "Do not …" for an action that is only not necessary.
- **One action in each step.** In a procedure, write one action in each numbered step. If two
  actions must occur at the same time, put them in one step.
- **Active voice and concrete verbs.** Write who or what does the action: "BundELF copies the
  libraries", not "the libraries are copied". Use verbs such as "run", "set", "remove"
  and "start". Do not use vague verbs such as "handle", "deal with" or "proceed".
- **Condition first.** Put a condition before the action: "If two binaries have the
  same filename, the bundle contains only the last one."
- **Warnings.** Start a warning with the instruction, then give the reason.
- **Articles.** Keep "the", "a" and "an". Do not remove them to make a sentence shorter.
- **Technical names.** Names of commands, files, options, variables and products are
  permitted. Put them in code format where they are literal text.

Do not use the ASD-STE100 dictionary of approved words. Use normal technical English words,
but give each word only one meaning in a document.

## Writing code and commit comments

Code comments and commit messages must **strictly** describe the current code's behaviour as
if the current code had been the intended end-state all along — never as a diff against, or a
retelling of the journey from, what came before. Strictly avoid narrative about: previous/prior
behaviour ("used to do X", "the old version had Y", "no longer Z"); the process that produced
the change ("refactored to...", "switched from...to...", "fixed a bug where..."); or things
tested/verified along the way ("confirmed live", "tested via...", "verified that..."). None of
that describes what the code *is* — it describes how it got there, and it rots the moment the
prior state is no longer live in anyone's head.

The **only** exception: documenting a specific edge case the current code depends on, where
*without* that documentation there's a real risk a future change silently regresses it — e.g. a
non-obvious patchelf/musl/glibc quirk, an ordering requirement, or an external contract the code
must keep satisfying. Even then, phrase it as a property of the current code ("X must happen
before Y, because Z" / "must stay a `<foo>` because the caller assumes..."), not as an account of
the bug that revealed it or how it was fixed.

This applies everywhere — inline code comments, doc comments, docs, and commit messages alike.
See "Commit messages" below for the specific, narrower case of branch-provenance/lineage
narrative. Testing done for a change belongs in its pull request description, not in the code
or the commit message.

Scope: this repo only — other repos have their own conventions; don't apply this rule there,
and don't edit their docs when sweeping this one.

## Repo scope: reference only this repo's own files

Docs, code comments and commit messages here should reference only files within this repo —
never a file that happens to exist elsewhere in the workspace (another checked-out repo, a
sibling directory, a scratch or plan file), whatever it is. If something relevant lives outside
this repo, incorporate the point that's actually relevant here directly, in this repo's own
words, rather than gesturing at such non-repo files. Public upstream projects (Docker,
patchelf, musl, glibc) may be named, with a URL where useful.

## Sweep for violations of the rules above before committing

Before committing non-trivial work, and always before a branch is merged to `main`, run a
compliance sweep of the changed files against the rules above: British English; the
Simplified Technical English rules, for `README.md` and `docs/`; no narrative history in docs
or comments; reference only this repo's own files; PR descriptions and commit messages clear and
self-contained, i.e. understandable by a reader who has only the
repository and the pull request (not the conversation, plan or branch history that produced
them).

Use disposable Haiku subagents, parallelised by area if appropriate, to read full files into
their context and judge them by a direct semantic reading — not grep/rg keyword search, which
misses paraphrased narrative and can only catch an external reference whose name is already
known in advance — then submit only a compact findings report (file:line, the text, which
rule, a one-line reason). Reserve a stronger model for adjudicating findings the sweep flags
as uncertain. Exclude vendored, generated and binary content.

- **Sweep `main` separately.** Violations already on `main`, in files a branch never touches,
  are fixed in their own small pull request rather than folded into an unrelated branch.
- **Where the fixes land.** Gather sweep fixes into one dedicated commit (per branch), rather
  than distributing each fix to the commit that introduced it.

## Commit authorship

Every commit's **Author** must be the real human contributor — never
`Claude <noreply@anthropic.com>`. Credit Claude via a `Co-Authored-By:` trailer instead, and
add no other Claude-related trailers or links: in particular, no `Claude-Session:` trailer
(a session link is meaningless to anyone else reading the history). In a
fresh environment, check `git config user.name` and `user.email` before the first commit, and
ask for the contributor's identity if it isn't set to it. Fix an unpushed bad-author commit
with `git commit --amend --author=...`; never rewrite one that's already shared without
explicit sign-off.

## Commit messages

Keep commit messages that land on `main` focused on the current change's *why* — not the
branch's own process history. Drop provenance/lineage narrative that becomes stale or
unreachable once the source branch is deleted, e.g. "Originally authored on `<branch>` (commit
`<hash>`)" or "Rebased directly onto main, reconciling with...". A `Raw-History:` trailer (see
below) is for genuine squash-rewrites, where it points at the one place the discarded pre-squash
history survives; a straight rebase that keeps each commit's own message and hash needs no such
trailer, since nothing is being discarded.

Say what the code does, with active verbs, and why, with "because" or "so that". Name what
performs each action, e.g. the script, a function or patchelf. State the problem that the change
prevents as a property of the code ("without X, Y happens"), not as history. A list of facts
that leaves the reader to work out how they are connected is not an explanation. Write a function
name with parentheses, e.g. `verify()`, so that it cannot be read as an ordinary word.

Format: a subject line of at most about 72 characters, in the imperative or as a
`<component>: <summary>` (e.g. `make-bundelf-bundle.sh: ...`, `tests: ...`); a blank line; a body
wrapped at 72 columns explaining what the change does and why, with user-visible options and
behaviour stated explicitly.

Pull request descriptions, unlike commit messages, are not hard-wrapped: write each paragraph
and list item as a single line. GitHub renders a line break within a paragraph or list item in
a description as a visible break, so wrapped text displays as ragged, broken lines.

A pull request's test steps go in one `bash` code block, which can be copied and run as a
whole. Announce each step with `echo`, and after each command whose outcome matters, `echo`
its exit status alongside the status expected, e.g.
`echo "=== second run exit status: $? (expect 1)"`, so that the output makes sense when pasted
back. Don't use `set -e`: chain with `&&` each step that is meaningless or unsafe after an
earlier one fails (e.g. a test run after its setup), and leave independent steps unchained, so
they run regardless.

A pull request may be raised while its tests are still running. Its description then says which
results are pending; as they come in, record them there, and push any fixes they call for to
the branch.

## Merging to `main`

`main` takes only clean commits. Every pull request lands by squash merge, with a commit
message written for `main` (not GitHub's default concatenation of the branch's commit
subjects), its subject ending in the pull request's number (e.g. `(#60)`). Before merging a
branch with more than one commit, preserve its history with a tag,
`git tag raw/<branch> origin/<branch> && git push origin raw/<branch>`, and end the squash
message with a trailer citing it:
```
Raw-History: raw/<branch> (<original-tip-short-hash>)
```

Once the changes in a pull request whose branch has more than one commit are complete (its
tests may still be running), its description ends with a "Squash commit message" section, for
use when it is squash-merged. The section
holds the subject and body in a fenced block, which keeps the body's 72-column wrapping. They
follow the rules in "Commit messages", with the subject ending in the pull request's number
(e.g. `(#60)`) as GitHub's own squash subjects do, and the body ending with the
`Raw-History:` trailer for the branch's tip and any `Co-Authored-By:` trailers. The message
describes the pull request's final diff against its base, not the branch's commits one by
one, and is updated whenever the branch changes.

### Stacked pull requests

When one pull request's branch is based on another's, update the dependent branch by merging
the base branch into it, not by rebasing, while both are open. Once the base lands on `main`,
merge `main` into the dependent branch (the squashed content is identical, so this resolves
cleanly) and retarget its pull request to `main`; its squash then contains only its own
change.

## Checking whether a branch already landed

Before concluding a **multi-commit** branch is unmerged, check for the `Raw-History:` trailer
— a squash-merged branch won't show up via a plain `git diff` or
`git merge-base --is-ancestor` check:

```sh
git log origin/main --format='%H %s' | while read hash subject; do
  raw=$(git show -s --format='%B' "$hash" | grep -oP 'Raw-History:\s*\K.*')
  [ -n "$raw" ] && echo "$hash  $subject  ::  $raw"
done
```

A single-commit branch carries no trailer; check whether its content is already on `main`.

## Messaging other Claude sessions

Messages between Claude sessions (e.g. one testing on another host) are fire-and-forget: a
successful send does not show that the message arrived, and a recipient otherwise replies only
once it has finished the work the message asks for, which may take hours. To tell a lost
message from one still being worked on:

- **Sending.** Give each message a first line that identifies it (e.g. "PR #44 test on
  arm64"), and ask the recipient to acknowledge receipt immediately, before acting on the rest
  of the message. This includes a message reporting results, so that its sender knows they
  arrived; only an acknowledgement itself asks for none.
- **Receiving.** When a message asks for an acknowledgement, send it first, before any other
  work on the message: name the message by its first line, and say whether you will act on it,
  and if not, why. Then do the work, and send the results as a separate message.
- **No acknowledgement.** Where none arrives by the recipient's next reply, or within a few
  minutes of a recipient that is idle, treat the message as lost and send it again, saying it
  is a resend. A recipient that receives the same message twice acknowledges and acts on it
  once.
