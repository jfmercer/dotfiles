"""Berth release metadata at the GitHub CLI boundary."""
import json
import unittest
from unittest.mock import patch

from helper import bump_deps, fixture_repo, read

PIN = "scripts/berth-pin.json"


def release(tag):
    return json.dumps({
        "tag_name": tag,
        "draft": False,
        "assets": [{"name": f"berth-{tag}-darwin-{arch}", "digest": "sha256:" + char * 64}
                   for arch, char in (("arm64", "a"), ("amd64", "b"))],
    })


class BerthReleaseTests(unittest.TestCase):
    def test_first_candidate_is_explicit_and_captures_both_asset_digests(self):
        with fixture_repo() as repo, patch.object(bump_deps, "gh_text", return_value=release("v1.0.0-rc1")) as api:
            rows = bump_deps.gather({"berth"}, berth_tag="v1.0.0-rc1")
            api.assert_called_once_with("repos/jfmercer/berth/releases/tags/v1.0.0-rc1")
            self.assertEqual(bump_deps.apply_versions(rows, dry=False), 1)
            self.assertEqual(json.loads(read(repo, PIN)), {
                "version": "v1.0.0-rc1", "sha256": {"arm64": "a" * 64, "amd64": "b" * 64},
            })

    def test_keep_reviewed_digests_when_a_tag_changes_or_an_architecture_disappears(self):
        old = json.dumps({"version": "v1.0.0", "sha256": {"arm64": "0" * 64, "amd64": "b" * 64}})
        with fixture_repo(**{PIN: old}) as repo, patch.object(bump_deps, "gh_text") as api:
            api.return_value = release("v1.0.0")
            with self.assertRaises(bump_deps.Problem):
                bump_deps.gather({"berth"})
            candidate = json.loads(release("v2.0.0"))
            candidate["assets"].pop()
            api.return_value = json.dumps(candidate)
            with self.assertRaises(bump_deps.Problem):
                bump_deps.gather({"berth"})
            api.return_value = release("v2.0.0").replace("sha256:", "md5:")
            with self.assertRaises(bump_deps.Problem):
                bump_deps.gather({"berth"})
            self.assertEqual(read(repo, PIN), old)

    def test_weekly_check_never_downgrades_a_candidate_or_requires_private_access(self):
        old = json.dumps({"version": "v2.0.0-rc1", "sha256": {"arm64": "0" * 64}})
        with fixture_repo(**{PIN: old}) as repo, patch.object(bump_deps, "gh_text") as api:
            api.return_value = release("v1.9.9")
            rows = bump_deps.gather({"berth"})
            self.assertEqual(bump_deps.apply_versions(rows, dry=False), 0)
            api.side_effect = bump_deps.Problem("404")
            self.assertEqual(bump_deps.gather({"berth"})[0].status, "unverifiable")
            self.assertEqual(read(repo, PIN), old)
            api.side_effect = None
            api.return_value = release("v2.0.0")
            rows = bump_deps.gather({"berth"})
            self.assertEqual(bump_deps.apply_versions(rows, dry=False), 1)
            self.assertEqual(json.loads(read(repo, PIN))["version"], "v2.0.0")
