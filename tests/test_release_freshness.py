import importlib.util
import io
import json
import os
import pathlib
import sys
import tempfile
import unittest
import urllib.error
from unittest import mock

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / ".github" / "scripts" / "check_release_freshness.py"


def _load_module():
    spec = importlib.util.spec_from_file_location("check_release_freshness", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


guard = _load_module()

SHA_OLD = "1" * 40
SHA_MID = "2" * 40
SHA_NEW = "3" * 40
SHA_TAG_OBJ = "4" * 40
REPO = "roundhouse-is/backshop"
TAG = "llamacpp-master-rocm10.2.0-gfx1201"
OTHER_TAG = "backshop-2026-12-22"
IMAGE = "ghcr.io/roundhouse-is/llamacpp:rocm10.2.0-gfx1201-master"


class FakeClient:
    def __init__(
        self,
        *,
        releases=None,
        tag_shas=None,
        latest=None,
        compares=None,
        oci_labels=None,
        raise_on=None,
    ):
        self.releases = dict(releases or {})
        self.tag_shas = dict(tag_shas or {})
        self.latest = latest
        self.compares = dict(compares or {})
        self.oci_labels = dict(oci_labels or {})
        self.raise_on = raise_on

    def get_release_by_tag(self, repo, tag):
        if self.raise_on == "release":
            raise RuntimeError("HTTP 500")
        return self.releases.get(tag)

    def get_tag_commit_sha(self, repo, tag):
        if self.raise_on == "tag":
            raise RuntimeError("HTTP 500")
        return self.tag_shas.get(tag)

    def get_latest_release(self, repo):
        if self.raise_on == "latest":
            raise RuntimeError("HTTP 500")
        return self.latest

    def compare_commits(self, repo, base_sha, head_sha):
        if self.raise_on == "compare":
            raise RuntimeError("HTTP 500")
        if base_sha == head_sha:
            return "identical"
        return self.compares.get((base_sha, head_sha), "ahead")

    def get_oci_image_labels(self, image):
        if self.raise_on == "oci":
            raise RuntimeError("HTTP 500")
        return self.oci_labels.get(image)


class _FakeResponse:
    def __init__(self, payload):
        self._raw = json.dumps(payload).encode("utf-8")

    def read(self):
        return self._raw

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False


def _http_error(code, url="https://api.github.com/test", message="err"):
    return urllib.error.HTTPError(
        url=url,
        code=code,
        msg=message,
        hdrs=None,
        fp=io.BytesIO(message.encode("utf-8")),
    )


class TestMetadataHelpers(unittest.TestCase):
    def test_round_trip(self):
        marker = guard.format_metadata(123456, 2, SHA_NEW.upper())
        self.assertEqual(
            marker,
            f"<!-- release-metadata: run_id=123456 run_attempt=2 repo_sha={SHA_NEW} -->",
        )
        parsed = guard.parse_metadata(f"# Release notes\n\n{marker}\n")
        self.assertEqual(
            parsed,
            {
                "run_id": "123456",
                "run_attempt": "2",
                "repo_sha": SHA_NEW,
            },
        )

    def test_missing_or_malformed(self):
        self.assertEqual(guard.parse_metadata(None), {})
        self.assertEqual(guard.parse_metadata(""), {})
        self.assertEqual(guard.parse_metadata("plain release notes"), {})
        self.assertEqual(guard.parse_metadata("<!-- release-metadata: repo_sha=bad -->"), {})
        self.assertEqual(
            guard.parse_metadata("<!-- release-metadata: run_id=7 repo_sha=bad -->"),
            {"run_id": "7"},
        )

    def test_format_validation(self):
        with self.assertRaises(ValueError):
            guard.format_metadata(0, 1, SHA_NEW)
        with self.assertRaises(ValueError):
            guard.format_metadata(1, 0, SHA_NEW)
        with self.assertRaises(ValueError):
            guard.format_metadata(1, 1, "short")

    def test_parse_image_ref(self):
        self.assertEqual(
            guard.parse_image_ref(IMAGE),
            ("ghcr.io", "roundhouse-is/llamacpp", "rocm10.2.0-gfx1201-master"),
        )
        with self.assertRaises(ValueError):
            guard.parse_image_ref("ghcr.io/roundhouse-is/llamacpp")
        with self.assertRaises(ValueError):
            guard.parse_image_ref("ghcr.io/roundhouse-is/llamacpp@sha256:" + "a" * 64)
        with self.assertRaises(ValueError):
            guard.parse_image_ref("invalid")


class TestEvaluateFreshness(unittest.TestCase):
    def test_new_release_on_default_branch_sets_latest(self):
        decision = guard.evaluate_freshness(
            FakeClient(),
            repo=REPO,
            release_tag=TAG,
            run_id=100,
            run_attempt=1,
            sha=SHA_NEW,
            ref="refs/heads/main",
        )
        self.assertTrue(decision.should_publish)
        self.assertTrue(decision.make_latest)

    def test_new_release_on_feature_branch_not_latest(self):
        decision = guard.evaluate_freshness(
            FakeClient(),
            repo=REPO,
            release_tag=TAG,
            run_id=100,
            run_attempt=1,
            sha=SHA_NEW,
            ref="refs/heads/topic/test",
        )
        self.assertTrue(decision.should_publish)
        self.assertFalse(decision.make_latest)

    def test_new_release_on_v_tag_sets_latest(self):
        decision = guard.evaluate_freshness(
            FakeClient(),
            repo=REPO,
            release_tag=TAG,
            run_id=100,
            run_attempt=1,
            sha=SHA_NEW,
            ref="refs/tags/v1.0.0",
        )
        self.assertTrue(decision.should_publish)
        self.assertTrue(decision.make_latest)

    def test_newer_run_id_same_or_descendant_commit(self):
        body = guard.format_metadata(100, 1, SHA_MID)
        client = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": body}},
            tag_shas={TAG: SHA_MID},
            compares={(SHA_MID, SHA_NEW): "ahead"},
        )
        decision = guard.evaluate_freshness(
            client,
            repo=REPO,
            release_tag=TAG,
            run_id=101,
            run_attempt=1,
            sha=SHA_NEW,
            ref="refs/heads/main",
        )
        self.assertTrue(decision.should_publish)
        self.assertTrue(decision.make_latest)

        decision_same = guard.evaluate_freshness(
            client,
            repo=REPO,
            release_tag=TAG,
            run_id=101,
            run_attempt=1,
            sha=SHA_MID,
            ref="refs/heads/main",
        )
        self.assertTrue(decision_same.should_publish)

    def test_same_run_id_equal_or_higher_attempt(self):
        body = guard.format_metadata(100, 2, SHA_MID)
        client = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": body}},
            tag_shas={TAG: SHA_MID},
        )
        for attempt in (2, 3):
            decision = guard.evaluate_freshness(
                client,
                repo=REPO,
                release_tag=TAG,
                run_id=100,
                run_attempt=attempt,
                sha=SHA_MID,
                ref="refs/heads/main",
            )
            self.assertTrue(decision.should_publish)

    def test_older_run_id_blocked_even_with_higher_attempt(self):
        body = guard.format_metadata(200, 1, SHA_NEW)
        client = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": body}},
            tag_shas={TAG: SHA_NEW},
        )
        decision = guard.evaluate_freshness(
            client,
            repo=REPO,
            release_tag=TAG,
            run_id=150,
            run_attempt=9,
            sha=SHA_NEW,
            ref="refs/heads/main",
        )
        self.assertFalse(decision.should_publish)
        self.assertFalse(decision.make_latest)
        self.assertIn("run_id=200", decision.reason)

    def test_same_run_id_older_attempt_blocked(self):
        body = guard.format_metadata(100, 3, SHA_MID)
        client = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": body}},
            tag_shas={TAG: SHA_MID},
        )
        decision = guard.evaluate_freshness(
            client,
            repo=REPO,
            release_tag=TAG,
            run_id=100,
            run_attempt=2,
            sha=SHA_MID,
            ref="refs/heads/main",
        )
        self.assertFalse(decision.should_publish)
        self.assertFalse(decision.make_latest)
        self.assertIn("run_attempt=3", decision.reason)

    def test_higher_run_id_on_older_commit_blocked(self):
        body = guard.format_metadata(100, 1, SHA_NEW)
        client_meta = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": body}},
            tag_shas={},
            compares={(SHA_NEW, SHA_OLD): "behind"},
        )
        decision_meta = guard.evaluate_freshness(
            client_meta,
            repo=REPO,
            release_tag=TAG,
            run_id=250,
            run_attempt=1,
            sha=SHA_OLD,
            ref="refs/heads/main",
        )
        self.assertFalse(decision_meta.should_publish)
        self.assertFalse(decision_meta.make_latest)

        client_tag = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": guard.format_metadata(100, 1, SHA_OLD)}},
            tag_shas={TAG: SHA_NEW},
            compares={(SHA_NEW, SHA_MID): "behind"},
        )
        decision_tag = guard.evaluate_freshness(
            client_tag,
            repo=REPO,
            release_tag=TAG,
            run_id=250,
            run_attempt=1,
            sha=SHA_MID,
            ref="refs/heads/main",
        )
        self.assertFalse(decision_tag.should_publish)
        self.assertFalse(decision_tag.make_latest)

    def test_legacy_release_without_metadata_uses_commit_ancestry(self):
        client_behind = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": "Legacy notes"}},
            tag_shas={TAG: SHA_NEW},
            compares={(SHA_NEW, SHA_OLD): "behind"},
        )
        self.assertFalse(
            guard.evaluate_freshness(
                client_behind,
                repo=REPO,
                release_tag=TAG,
                run_id=5,
                run_attempt=1,
                sha=SHA_OLD,
                ref="refs/heads/main",
            ).should_publish
        )

        client_ahead = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": "Legacy notes"}},
            tag_shas={TAG: SHA_OLD},
            compares={(SHA_OLD, SHA_NEW): "ahead"},
        )
        decision_ahead = guard.evaluate_freshness(
            client_ahead,
            repo=REPO,
            release_tag=TAG,
            run_id=5,
            run_attempt=1,
            sha=SHA_NEW,
            ref="refs/heads/main",
        )
        self.assertTrue(decision_ahead.should_publish)
        self.assertTrue(decision_ahead.make_latest)

    def test_make_latest_preserved_when_other_latest_is_newer_run(self):
        latest_body = guard.format_metadata(500, 1, SHA_MID)
        client = FakeClient(
            latest={"tag_name": OTHER_TAG, "body": latest_body},
            tag_shas={OTHER_TAG: SHA_MID},
        )
        decision = guard.evaluate_freshness(
            client,
            repo=REPO,
            release_tag=TAG,
            run_id=400,
            run_attempt=1,
            sha=SHA_NEW,
            ref="refs/heads/main",
        )
        self.assertTrue(decision.should_publish)
        self.assertFalse(decision.make_latest)
        self.assertIn(OTHER_TAG, decision.latest_reason)

    def test_make_latest_preserved_when_behind_other_latest_commit(self):
        latest_body = guard.format_metadata(100, 1, SHA_NEW)
        client = FakeClient(
            latest={"tag_name": OTHER_TAG, "body": latest_body},
            tag_shas={OTHER_TAG: SHA_NEW},
            compares={(SHA_NEW, SHA_OLD): "behind"},
        )
        decision = guard.evaluate_freshness(
            client,
            repo=REPO,
            release_tag=TAG,
            run_id=200,
            run_attempt=1,
            sha=SHA_OLD,
            ref="refs/heads/main",
        )
        self.assertTrue(decision.should_publish)
        self.assertFalse(decision.make_latest)

    def test_updating_current_latest_keeps_make_latest_true(self):
        existing_body = guard.format_metadata(100, 1, SHA_MID)
        client = FakeClient(
            releases={TAG: {"tag_name": TAG, "body": existing_body}},
            tag_shas={TAG: SHA_MID},
            latest={"tag_name": TAG, "body": existing_body},
            compares={(SHA_MID, SHA_NEW): "ahead"},
        )
        decision = guard.evaluate_freshness(
            client,
            repo=REPO,
            release_tag=TAG,
            run_id=101,
            run_attempt=1,
            sha=SHA_NEW,
            ref="refs/heads/main",
        )
        self.assertTrue(decision.should_publish)
        self.assertTrue(decision.make_latest)

    def test_api_errors_propagate_fail_closed(self):
        for target in ("release", "tag", "latest", "compare"):
            client = FakeClient(
                releases={TAG: {"tag_name": TAG, "body": ""}} if target == "compare" else {},
                tag_shas={TAG: SHA_OLD} if target == "compare" else {},
                raise_on=target,
            )
            with self.assertRaises(RuntimeError):
                guard.evaluate_freshness(
                    client,
                    repo=REPO,
                    release_tag=TAG,
                    run_id=1,
                    run_attempt=1,
                    sha=SHA_NEW,
                    ref="refs/heads/main",
                )


class TestEvaluateOCIFreshness(unittest.TestCase):
    def test_missing_remote_tag_is_fresh(self):
        decision = guard.evaluate_oci_freshness(
            FakeClient(),
            repo=REPO,
            image=IMAGE,
            run_id=100,
            run_attempt=1,
            sha=SHA_NEW,
        )
        self.assertTrue(decision.should_push)

    def test_legacy_image_without_ci_labels_is_fresh(self):
        client = FakeClient(oci_labels={IMAGE: {"org.opencontainers.image.revision": SHA_OLD}})
        decision = guard.evaluate_oci_freshness(
            client,
            repo=REPO,
            image=IMAGE,
            run_id=100,
            run_attempt=1,
            sha=SHA_NEW,
        )
        self.assertTrue(decision.should_push)

    def test_newer_run_id_and_retry_are_fresh(self):
        client = FakeClient(
            oci_labels={
                IMAGE: {
                    guard.LABEL_RUN_ID: "100",
                    guard.LABEL_RUN_ATTEMPT: "2",
                    guard.LABEL_REPO_SHA: SHA_MID,
                }
            },
            compares={(SHA_MID, SHA_NEW): "ahead"},
        )
        self.assertTrue(
            guard.evaluate_oci_freshness(
                client, repo=REPO, image=IMAGE, run_id=101, run_attempt=1, sha=SHA_NEW
            ).should_push
        )
        self.assertTrue(
            guard.evaluate_oci_freshness(
                client, repo=REPO, image=IMAGE, run_id=100, run_attempt=2, sha=SHA_MID
            ).should_push
        )
        self.assertTrue(
            guard.evaluate_oci_freshness(
                client, repo=REPO, image=IMAGE, run_id=100, run_attempt=3, sha=SHA_MID
            ).should_push
        )

    def test_older_run_id_blocked(self):
        client = FakeClient(
            oci_labels={
                IMAGE: {
                    guard.LABEL_RUN_ID: "200",
                    guard.LABEL_RUN_ATTEMPT: "1",
                    guard.LABEL_REPO_SHA: SHA_NEW,
                }
            }
        )
        decision = guard.evaluate_oci_freshness(
            client, repo=REPO, image=IMAGE, run_id=150, run_attempt=5, sha=SHA_NEW
        )
        self.assertFalse(decision.should_push)
        self.assertIn("run_id=200", decision.reason)

    def test_same_run_id_older_attempt_blocked(self):
        client = FakeClient(
            oci_labels={
                IMAGE: {
                    guard.LABEL_RUN_ID: "200",
                    guard.LABEL_RUN_ATTEMPT: "3",
                    guard.LABEL_REPO_SHA: SHA_MID,
                }
            }
        )
        decision = guard.evaluate_oci_freshness(
            client, repo=REPO, image=IMAGE, run_id=200, run_attempt=2, sha=SHA_MID
        )
        self.assertFalse(decision.should_push)
        self.assertIn("run_attempt=3", decision.reason)

    def test_higher_run_id_behind_remote_repo_sha_blocked(self):
        client = FakeClient(
            oci_labels={
                IMAGE: {
                    guard.LABEL_RUN_ID: "100",
                    guard.LABEL_RUN_ATTEMPT: "1",
                    guard.LABEL_REPO_SHA: SHA_NEW,
                }
            },
            compares={(SHA_NEW, SHA_OLD): "behind"},
        )
        decision = guard.evaluate_oci_freshness(
            client, repo=REPO, image=IMAGE, run_id=250, run_attempt=1, sha=SHA_OLD
        )
        self.assertFalse(decision.should_push)
        self.assertIn("behind", decision.reason)

    def test_oci_error_fails_closed(self):
        with self.assertRaises(RuntimeError):
            guard.evaluate_oci_freshness(
                FakeClient(raise_on="oci"),
                repo=REPO,
                image=IMAGE,
                run_id=1,
                run_attempt=1,
                sha=SHA_NEW,
            )


class TestGitHubAPIClient(unittest.TestCase):
    def test_tag_ref_prefix_list_no_exact_match_returns_none(self):
        client = guard.GitHubAPIClient(token="test-token")
        payload = [
            {"ref": f"refs/tags/{TAG}-bench", "object": {"type": "commit", "sha": SHA_NEW}},
            {"ref": f"refs/tags/{TAG}-v2", "object": {"type": "commit", "sha": SHA_MID}},
        ]
        with mock.patch("urllib.request.urlopen", return_value=_FakeResponse(payload)):
            self.assertIsNone(client.get_tag_commit_sha(REPO, TAG))

    def test_tag_ref_prefix_list_exact_match_returns_sha(self):
        client = guard.GitHubAPIClient(token="test-token")
        payload = [
            {"ref": f"refs/tags/{TAG}-other", "object": {"type": "commit", "sha": SHA_OLD}},
            {"ref": f"refs/tags/{TAG}", "object": {"type": "commit", "sha": SHA_NEW}},
        ]
        with mock.patch("urllib.request.urlopen", return_value=_FakeResponse(payload)):
            self.assertEqual(client.get_tag_commit_sha(REPO, TAG), SHA_NEW)

    def test_annotated_tag_peels_to_commit_sha(self):
        client = guard.GitHubAPIClient(token="test-token")
        responses = [
            _FakeResponse({"ref": f"refs/tags/{TAG}", "object": {"type": "tag", "sha": SHA_TAG_OBJ}}),
            _FakeResponse({"object": {"type": "commit", "sha": SHA_NEW}}),
        ]
        with mock.patch("urllib.request.urlopen", side_effect=responses) as patched:
            sha = client.get_tag_commit_sha(REPO, TAG)
            self.assertEqual(sha, SHA_NEW)
            self.assertEqual(patched.call_count, 2)
            self.assertIn(f"/git/tags/{SHA_TAG_OBJ}", patched.call_args_list[1].args[0].full_url)

    def test_404_and_500_behavior(self):
        client = guard.GitHubAPIClient(token="test-token")
        with mock.patch("urllib.request.urlopen", side_effect=_http_error(404)):
            self.assertIsNone(client.get_release_by_tag(REPO, TAG))
            self.assertIsNone(client.get_latest_release(REPO))
            self.assertIsNone(client.compare_commits(REPO, SHA_OLD, SHA_NEW))

        with mock.patch("urllib.request.urlopen", side_effect=_http_error(500, message="boom")):
            with self.assertRaises(RuntimeError):
                client.get_release_by_tag(REPO, TAG)

        with mock.patch("urllib.request.urlopen", side_effect=urllib.error.URLError("down")):
            with self.assertRaises(RuntimeError):
                client.get_latest_release(REPO)

    def test_oci_index_skips_attestation_and_reads_linux_amd64_labels(self):
        client = guard.GitHubAPIClient(token="test-token")
        responses = [
            _FakeResponse({"token": "pull-tok"}),
            _FakeResponse(
                {
                    "manifests": [
                        {
                            "digest": "sha256:attest",
                            "platform": {"os": "unknown", "architecture": "unknown"},
                            "annotations": {"vnd.docker.reference.type": "attestation-manifest"},
                        },
                        {
                            "digest": "sha256:arm64",
                            "platform": {"os": "linux", "architecture": "arm64"},
                        },
                        {
                            "digest": "sha256:amd64",
                            "platform": {"os": "linux", "architecture": "amd64"},
                        },
                    ]
                }
            ),
            _FakeResponse({"config": {"digest": "sha256:cfg123"}}),
            _FakeResponse(
                {
                    "config": {
                        "Labels": {
                            guard.LABEL_RUN_ID: "42",
                            guard.LABEL_RUN_ATTEMPT: "1",
                            guard.LABEL_REPO_SHA: SHA_NEW,
                        }
                    }
                }
            ),
        ]
        with mock.patch("urllib.request.urlopen", side_effect=responses) as patched:
            labels = client.get_oci_image_labels(IMAGE)
            self.assertEqual(labels[guard.LABEL_RUN_ID], "42")
            self.assertEqual(labels[guard.LABEL_REPO_SHA], SHA_NEW)
            self.assertIn("/manifests/sha256:amd64", patched.call_args_list[2].args[0].full_url)

    def test_oci_manifest_404_returns_none_and_500_raises(self):
        client = guard.GitHubAPIClient(token="test-token")
        with mock.patch(
            "urllib.request.urlopen",
            side_effect=[_FakeResponse({"token": "pull-tok"}), _http_error(404)],
        ):
            self.assertIsNone(client.get_oci_image_labels(IMAGE))

        with mock.patch(
            "urllib.request.urlopen",
            side_effect=_http_error(500, message="registry down"),
        ):
            with self.assertRaises(RuntimeError):
                client.get_oci_image_labels(IMAGE)


class TestCLI(unittest.TestCase):
    def test_format_metadata_cli(self):
        buf = io.StringIO()
        with mock.patch("sys.stdout", buf):
            rc = guard.main(
                [
                    "--mode",
                    "format-metadata",
                    "--run-id",
                    "999",
                    "--run-attempt",
                    "1",
                    "--sha",
                    SHA_NEW,
                ]
            )
        self.assertEqual(rc, 0)
        self.assertEqual(
            buf.getvalue().strip(),
            f"<!-- release-metadata: run_id=999 run_attempt=1 repo_sha={SHA_NEW} -->",
        )

    def test_missing_token_fails_closed(self):
        env = {k: v for k, v in os.environ.items() if k not in ("GH_TOKEN", "GITHUB_TOKEN")}
        for mode_args in (
            ["--mode", "release", "--repo", REPO, "--release-tag", TAG, "--run-id", "10", "--run-attempt", "1", "--sha", SHA_NEW, "--ref", "refs/heads/main"],
            ["--mode", "oci-push", "--repo", REPO, "--image", IMAGE, "--run-id", "10", "--run-attempt", "1", "--sha", SHA_NEW],
        ):
            err = io.StringIO()
            with mock.patch.dict(os.environ, env, clear=True), mock.patch("sys.stderr", err):
                rc = guard.main(mode_args)
            self.assertEqual(rc, 1)
            self.assertIn("::error::", err.getvalue())

    def test_cli_release_skipped_writes_outputs_and_summary(self):
        body = guard.format_metadata(200, 1, SHA_NEW)
        with tempfile.TemporaryDirectory() as tmp:
            out_path = os.path.join(tmp, "output.txt")
            sum_path = os.path.join(tmp, "summary.md")
            fake = FakeClient(
                releases={TAG: {"tag_name": TAG, "body": body}},
                tag_shas={TAG: SHA_NEW},
            )
            stdout = io.StringIO()
            with (
                mock.patch.dict(os.environ, {"GH_TOKEN": "tok"}, clear=False),
                mock.patch.object(guard, "GitHubAPIClient", return_value=fake),
                mock.patch("sys.stdout", stdout),
            ):
                rc = guard.main(
                    [
                        "--mode",
                        "release",
                        "--repo",
                        REPO,
                        "--release-tag",
                        TAG,
                        "--run-id",
                        "120",
                        "--run-attempt",
                        "1",
                        "--sha",
                        SHA_MID,
                        "--ref",
                        "refs/heads/main",
                        "--github-output",
                        out_path,
                        "--step-summary",
                        sum_path,
                    ]
                )
            self.assertEqual(rc, 0)
            self.assertIn("::warning::Skipping release", stdout.getvalue())
            output_text = pathlib.Path(out_path).read_text(encoding="utf-8")
            self.assertIn("should_publish=false\n", output_text)
            self.assertIn("make_latest=false\n", output_text)
            self.assertIn("Release skipped", pathlib.Path(sum_path).read_text(encoding="utf-8"))

    def test_cli_oci_push_exit_codes(self):
        with tempfile.TemporaryDirectory() as tmp:
            sum_path = os.path.join(tmp, "summary.md")
            stale_client = FakeClient(
                oci_labels={
                    IMAGE: {
                        guard.LABEL_RUN_ID: "300",
                        guard.LABEL_RUN_ATTEMPT: "1",
                        guard.LABEL_REPO_SHA: SHA_NEW,
                    }
                }
            )
            stdout = io.StringIO()
            with (
                mock.patch.dict(os.environ, {"GH_TOKEN": "tok"}, clear=False),
                mock.patch.object(guard, "GitHubAPIClient", return_value=stale_client),
                mock.patch("sys.stdout", stdout),
            ):
                rc_stale = guard.main(
                    [
                        "--mode",
                        "oci-push",
                        "--repo",
                        REPO,
                        "--image",
                        IMAGE,
                        "--run-id",
                        "200",
                        "--run-attempt",
                        "1",
                        "--sha",
                        SHA_NEW,
                        "--step-summary",
                        sum_path,
                    ]
                )
            self.assertEqual(rc_stale, 2)
            self.assertIn("::warning::Skipping stale OCI push", stdout.getvalue())
            self.assertIn("OCI push skipped", pathlib.Path(sum_path).read_text(encoding="utf-8"))

            fresh_client = FakeClient(oci_labels={})
            with (
                mock.patch.dict(os.environ, {"GH_TOKEN": "tok"}, clear=False),
                mock.patch.object(guard, "GitHubAPIClient", return_value=fresh_client),
                mock.patch("sys.stdout", io.StringIO()),
            ):
                rc_fresh = guard.main(
                    [
                        "--mode",
                        "oci-push",
                        "--repo",
                        REPO,
                        "--image",
                        IMAGE,
                        "--run-id",
                        "200",
                        "--run-attempt",
                        "1",
                        "--sha",
                        SHA_NEW,
                    ]
                )
            self.assertEqual(rc_fresh, 0)
