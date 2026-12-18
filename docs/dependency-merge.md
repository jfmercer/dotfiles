# Squash-merging weekly dependency updates

## Preflight evidence (2026-12-18)

[Dotfiles PR 164](https://github.com/jfmercer/dotfiles/pull/164) came from
`deps/bump-pins`. The runner set both identities to `github-actions[bot]`
and ran `git commit --all` without signing. The PAT authenticated the push
and opened the PR as jfmercer. GitHub reported `false, unsigned` for both
the head (`d0870ff1`) and the landed commit (`bf504f5c`). That historical
merge doesn't establish eligibility under the new rules.
[GitHub checks the test merge](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-signed-commits)
and can reject an unsigned head even when the author squashes.

[Arsenale PR 25](https://github.com/jfmercer/arsenale/pull/25) is the
equivalent live case. Its active ruleset 29389969 matched
[our policy](../.github/rulesets/master.json), including an empty bypass
list. Both PR commits verified. The head (`7aad5e4f`) used SSH. The PR
author jfmercer merged it as a single verified commit (`5c96baef`, one
parent). Rule suite 5936374824 recorded `pass` for all seven active rules,
including signatures, PR and linear history. This demonstrates eligibility
for the signed path. It predates the updated dotfiles job.

Reproduce with authenticated GitHub CLI and jq. Rule suite history may
expire, and the ruleset endpoint returns current settings. Use an account
with ruleset write access to see bypass actors.

```sh
for pr in jfmercer/dotfiles/pulls/164 jfmercer/arsenale/pulls/25; do
  repo=${pr%/pulls/*}
  gh api "repos/$pr" --jq '[.user.login,.merged_by.login,.head.ref,.head.sha,.merge_commit_sha]'
  gh api "repos/$pr/commits" --jq '.[] | [.sha,.commit.verification.verified,.commit.verification.reason,.commit.verification.signature[:30]]'
  landed=$(gh api "repos/$pr" --jq .merge_commit_sha)
  gh api "repos/$repo/commits/$landed" --jq '[.sha,(.parents|length),.commit.verification.verified,.commit.verification.reason]'
done
gh api repos/jfmercer/arsenale/rulesets/29389969 |
  jq --slurpfile policy .github/rulesets/master.json '{name,target,enforcement,conditions,rules,bypass_actors} == $policy[0]'
gh api repos/jfmercer/arsenale/rulesets/rule-suites/5936374824 \
  --jq '[.ref,.after_sha,.result, (.rule_evaluations[] | [.rule_type,.enforcement,.result])]'
```

## What the job verifies

Git signs the whole change locally with the owner's GitHub noreply address.
This preserves executable modes such as `install.sh` in PR 164. The signing
step has no PAT and removes the temporary key on exit. The next step pushes
only to `deps/bump-pins`, then requires GitHub to report `true` and `valid`
for the exact SHA before running PR commands. A push already updates any
open PR, so don't merge after a failed run, even if PR CI passes.

In an isolated checkout, running the signing step with a disposable Ed25519
key produced a commit that passed `git verify-commit` with the corresponding
allowed signer and retained mode 100755. With a local bare remote and
simulated GitHub responses, the publication step rejected master, stopped
before PR creation on `false / unknown_key` and reached PR creation on
`true / valid`. A missing key failed the signing step.

## One-time setup before the next bump

Use the repository owner (jfmercer) for signing and keep the existing
repository-scoped `DEPS_PR_TOKEN` with Contents, Pull requests and Workflows
write. In Settings → Environments create `dependency-signing`. Under
**Deployment branches and tags**, select **Selected branches and tags**
and allow only the branch `master` (no tags). Verify this restriction before
adding the key. Store it only in that environment. A repository secret
would let workflows on other branches request it.

Generate a fresh passphrase-free SSH key in a private temporary directory
on a trusted machine. Register **only the public key** as a
[signing key](https://docs.github.com/en/authentication/managing-commit-signature-verification/adding-a-new-ssh-key-to-your-github-account),
never as an authentication or deploy key. Don't reuse a personal key.
Anyone who obtains the private key can sign commits as that account,
including outside this repository. Revoke the signing key if exposed.

```sh
dir=$(mktemp -d)
ssh-keygen -q -t ed25519 -N '' -C dotfiles-weekly -f "$dir/weekly"
cat "$dir/weekly.pub"
# Register the public key in GitHub account settings before continuing.
gh secret set DEPS_SIGNING_KEY --env dependency-signing -R jfmercer/dotfiles < "$dir/weekly"
rm "$dir/weekly" "$dir/weekly.pub"
rmdir "$dir"
```

## Maintainer check

1. Run **Dependency staleness** from master when pins are stale. A no-op
   run gives no signing evidence. If an existing PR belongs to another
   account, close it and rerun so the PAT owner opens the replacement.
2. Confirm the PR head matches the job's signed SHA and the author is the
   PAT owner. Review the compare links, workflow changes and lockfile.
   Wait for PR CI (including apply and workflows) even though the target
   ruleset lists no required checks.
3. As that maintainer, choose **Squash and merge** only when GitHub offers
   it without bypass. If blocked, inspect the head verification reason,
   key registration and active rules. Fix the cause and rerun the job.
   Never push to master or relax protection.
4. For FT-84, repeat the queries above with the new dotfiles PR. Match its
   landed SHA to the master entry in
   `gh api repos/jfmercer/dotfiles/rulesets/rule-suites`. Record the PR,
   verified head and landed SHAs, and a passing suite for the active ruleset.
