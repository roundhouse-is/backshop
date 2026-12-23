#!/usr/bin/env python3
"""Fail-closed freshness and tag-protection guard for GitHub Releases and GHCR.

Prevents older or slower CI runs from overwriting a newer GitHub Release tag,
hijacking the repository's Latest release pointer, or overwriting a newer GHCR
OCI image tag. Uses only the Python standard library and fails closed (exit 1)
on API, registry, or auth errors.

Uses globally monotonic (run_id, run_attempt) plus git commit ancestry rather
than run_number because build-and-release.yml is called from multiple workflows.

Modes:
  format-metadata  Print an HTML comment recording run identity and repo SHA.
  release          Check a GitHub Release tag and Latest pointer; write
                   should_publish, make_latest, and reason to $GITHUB_OUTPUT.
  oci-push         Check a remote GHCR image tag's dev.backshop.ci.* labels.
                   Exits 0 (fresh), 2 (stale, skip push), or 1 (error).
"""

from __future__ import annotations

import argparse
import base64
import dataclasses
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Protocol

SHA_RE = re.compile(r"^[0-9a-fA-F]{40}$")
METADATA_RE = re.compile(r"<!--\s*release-metadata:\s*([^>]+?)\s*-->")
PAIR_RE = re.compile(r"([a-z_]+)=([^\s]+)")
MAX_TAG_PEEL_DEPTH = 5

LABEL_RUN_ID = "dev.backshop.ci.run_id"
LABEL_RUN_ATTEMPT = "dev.backshop.ci.run_attempt"
LABEL_REPO_SHA = "dev.backshop.ci.repo_sha"

MANIFEST_ACCEPT = ", ".join(
    (
        "application/vnd.oci.image.index.v1+json",
        "application/vnd.docker.distribution.manifest.list.v2+json",
        "application/vnd.oci.image.manifest.v1+json",
        "application/vnd.docker.distribution.manifest.v2+json",
    )
)


class GitHubClientProtocol(Protocol):
    def get_release_by_tag(self, repo: str, tag: str) -> dict[str, Any] | None: ...

    def get_tag_commit_sha(self, repo: str, tag: str) -> str | None: ...

    def get_latest_release(self, repo: str) -> dict[str, Any] | None: ...

    def compare_commits(self, repo: str, base_sha: str, head_sha: str) -> str | None: ...


class OCIClientProtocol(Protocol):
    def get_oci_image_labels(self, image: str) -> dict[str, str] | None: ...

    def compare_commits(self, repo: str, base_sha: str, head_sha: str) -> str | None: ...


@dataclasses.dataclass(frozen=True)
class FreshnessDecision:
    should_publish: bool
    make_latest: bool
    reason: str
    latest_reason: str


@dataclasses.dataclass(frozen=True)
class OCIPushDecision:
    should_push: bool
    reason: str


def _validate_positive_int(name: str, value: int) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 1:
        raise ValueError(f"{name} must be an integer >= 1 (got {value!r})")
    return value


def _validate_sha(name: str, sha: str) -> str:
    if not isinstance(sha, str) or not SHA_RE.match(sha):
        raise ValueError(f"{name} must be a 40-character hex SHA (got {sha!r})")
    return sha.lower()


def _parse_optional_positive_int(raw: str | None) -> int | None:
    if raw is None or not isinstance(raw, str) or not raw.isdigit():
        return None
    value = int(raw)
    return value if value >= 1 else None


def _sanitize_line(text: str) -> str:
    return " ".join(text.splitlines()).strip()


def format_metadata(run_id: int, run_attempt: int, repo_sha: str) -> str:
    rid = _validate_positive_int("run_id", run_id)
    ra = _validate_positive_int("run_attempt", run_attempt)
    sha = _validate_sha("repo_sha", repo_sha)
    return f"<!-- release-metadata: run_id={rid} run_attempt={ra} repo_sha={sha} -->"


def parse_metadata(body: str | None) -> dict[str, str]:
    if not body:
        return {}
    match = METADATA_RE.search(body)
    if not match:
        return {}
    parsed: dict[str, str] = {}
    for key, val in PAIR_RE.findall(match.group(1)):
        if key in {"run_id", "run_attempt", "repo_sha"}:
            parsed[key] = val
    if "repo_sha" in parsed:
        if SHA_RE.match(parsed["repo_sha"]):
            parsed["repo_sha"] = parsed["repo_sha"].lower()
        else:
            del parsed["repo_sha"]
    return parsed


def parse_image_ref(image: str) -> tuple[str, str, str]:
    if not image or "/" not in image:
        raise ValueError(f"invalid OCI image reference: {image!r}")
    if "@" in image:
        raise ValueError(f"digest-pinned image reference has no mutable tag: {image!r}")
    registry, rest = image.split("/", 1)
    if ":" not in rest:
        raise ValueError(f"OCI image reference must include a tag: {image!r}")
    repository, tag = rest.rsplit(":", 1)
    if not registry or not repository or not tag:
        raise ValueError(f"invalid OCI image reference: {image!r}")
    return registry, repository, tag


def _select_manifest_digest(index: dict[str, Any]) -> str | None:
    manifests = index.get("manifests")
    if not isinstance(manifests, list):
        return None
    fallback: str | None = None
    for entry in manifests:
        if not isinstance(entry, dict):
            continue
        annotations = entry.get("annotations") or {}
        if isinstance(annotations, dict) and annotations.get("vnd.docker.reference.type") == "attestation-manifest":
            continue
        platform = entry.get("platform") or {}
        os_name = platform.get("os") if isinstance(platform, dict) else None
        arch = platform.get("architecture") if isinstance(platform, dict) else None
        if os_name == "unknown":
            continue
        digest = entry.get("digest")
        if not isinstance(digest, str) or not digest:
            continue
        if os_name == "linux" and arch == "amd64":
            return digest
        if fallback is None:
            fallback = digest
    return fallback


class GitHubAPIClient:
    """Minimal stdlib GitHub REST + OCI Distribution v2 client (fail closed)."""

    def __init__(self, token: str, api_url: str = "https://api.github.com", timeout: int = 20) -> None:
        if not token:
            raise ValueError("GitHub API token is required")
        self.token = token
        self.api_url = api_url.rstrip("/")
        self.timeout = timeout
        self._oci_tokens: dict[tuple[str, str], str] = {}

    def _request_json(
        self,
        url: str,
        headers: dict[str, str],
        *,
        allow_404: bool = False,
        label: str | None = None,
    ) -> Any:
        req = urllib.request.Request(url, method="GET", headers=headers)
        desc = label or url
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as resp:
                raw = resp.read().decode("utf-8")
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as exc:
            if allow_404 and exc.code == 404:
                return None
            detail = ""
            try:
                detail = exc.read().decode("utf-8", errors="replace").strip()
            except OSError:
                pass
            suffix = f": {detail}" if detail else ""
            raise RuntimeError(f"GET {desc} returned HTTP {exc.code}{suffix}") from exc
        except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError) as exc:
            raise RuntimeError(f"GET {desc} failed: {exc}") from exc

    def _get_github_json(self, path: str, *, allow_404: bool = False) -> Any:
        return self._request_json(
            f"{self.api_url}{path}",
            headers={
                "Accept": "application/vnd.github+json",
                "Authorization": f"Bearer {self.token}",
                "X-GitHub-Api-Version": "2022-11-28",
                "User-Agent": "backshop-ci",
            },
            allow_404=allow_404,
            label=f"GitHub API {path}",
        )

    def get_release_by_tag(self, repo: str, tag: str) -> dict[str, Any] | None:
        encoded_tag = urllib.parse.quote(tag, safe="")
        data = self._get_github_json(f"/repos/{repo}/releases/tags/{encoded_tag}", allow_404=True)
        if data is None:
            return None
        if not isinstance(data, dict):
            raise RuntimeError(f"unexpected release payload for tag {tag!r}")
        return data

    def get_tag_commit_sha(self, repo: str, tag: str) -> str | None:
        encoded_tag = urllib.parse.quote(tag, safe="")
        data = self._get_github_json(f"/repos/{repo}/git/ref/tags/{encoded_tag}", allow_404=True)
        if data is None:
            return None

        target_ref = f"refs/tags/{tag}"
        ref_obj: dict[str, Any] | None = None
        if isinstance(data, list):
            for item in data:
                if isinstance(item, dict) and item.get("ref") == target_ref:
                    ref_obj = item
                    break
            if ref_obj is None:
                return None
        elif isinstance(data, dict):
            if data.get("ref") not in (None, target_ref):
                return None
            ref_obj = data
        else:
            raise RuntimeError(f"unexpected git ref payload for tag {tag!r}")

        obj = ref_obj.get("object")
        if not isinstance(obj, dict):
            raise RuntimeError(f"missing object in git ref for tag {tag!r}")

        obj_type = obj.get("type")
        obj_sha = obj.get("sha")
        depth = 0
        while obj_type == "tag":
            depth += 1
            if depth > MAX_TAG_PEEL_DEPTH:
                raise RuntimeError(f"annotated tag chain too deep for tag {tag!r}")
            if not isinstance(obj_sha, str) or not SHA_RE.match(obj_sha):
                raise RuntimeError(f"invalid annotated tag sha for tag {tag!r}: {obj_sha!r}")
            tag_data = self._get_github_json(f"/repos/{repo}/git/tags/{obj_sha}", allow_404=False)
            if not isinstance(tag_data, dict) or not isinstance(tag_data.get("object"), dict):
                raise RuntimeError(f"unexpected annotated tag payload for {obj_sha}")
            obj = tag_data["object"]
            obj_type = obj.get("type")
            obj_sha = obj.get("sha")

        if obj_type == "commit" and isinstance(obj_sha, str) and SHA_RE.match(obj_sha):
            return obj_sha.lower()
        return None

    def get_latest_release(self, repo: str) -> dict[str, Any] | None:
        data = self._get_github_json(f"/repos/{repo}/releases/latest", allow_404=True)
        if data is None:
            return None
        if not isinstance(data, dict):
            raise RuntimeError("unexpected latest release payload")
        return data

    def compare_commits(self, repo: str, base_sha: str, head_sha: str) -> str | None:
        base_norm = _validate_sha("base_sha", base_sha)
        head_norm = _validate_sha("head_sha", head_sha)
        if base_norm == head_norm:
            return "identical"
        data = self._get_github_json(f"/repos/{repo}/compare/{base_norm}...{head_norm}", allow_404=True)
        if data is None:
            print(
                f"note: commit comparison {base_norm}...{head_norm} returned 404; skipping ancestry check for that SHA",
                file=sys.stderr,
            )
            return None
        if not isinstance(data, dict) or not isinstance(data.get("status"), str):
            raise RuntimeError(f"unexpected compare payload for {base_norm}...{head_norm}")
        return data["status"]

    def _get_oci_pull_token(self, registry: str, repository: str) -> str:
        key = (registry, repository)
        if key in self._oci_tokens:
            return self._oci_tokens[key]
        basic = base64.b64encode(f"token:{self.token}".encode("utf-8")).decode("ascii")
        scope = urllib.parse.quote(repository, safe="/")
        data = self._request_json(
            f"https://{registry}/token?scope=repository:{scope}:pull",
            headers={
                "Accept": "application/json",
                "Authorization": f"Basic {basic}",
                "User-Agent": "backshop-ci",
            },
            allow_404=False,
            label=f"OCI token for {registry}/{repository}",
        )
        token = data.get("token") if isinstance(data, dict) else None
        if not isinstance(token, str) or not token:
            raise RuntimeError(f"missing pull token in response for {registry}/{repository}")
        self._oci_tokens[key] = token
        return token

    def get_oci_image_labels(self, image: str) -> dict[str, str] | None:
        registry, repository, tag = parse_image_ref(image)
        pull_token = self._get_oci_pull_token(registry, repository)
        manifest_headers = {
            "Accept": MANIFEST_ACCEPT,
            "Authorization": f"Bearer {pull_token}",
            "User-Agent": "backshop-ci",
        }
        encoded_tag = urllib.parse.quote(tag, safe="")
        manifest = self._request_json(
            f"https://{registry}/v2/{repository}/manifests/{encoded_tag}",
            headers=manifest_headers,
            allow_404=True,
            label=f"OCI manifest {image}",
        )
        if manifest is None:
            return None
        if not isinstance(manifest, dict):
            raise RuntimeError(f"unexpected OCI manifest payload for {image}")

        if "manifests" in manifest:
            selected = _select_manifest_digest(manifest)
            if not selected:
                raise RuntimeError(f"no suitable manifest found in index for {image}")
            manifest = self._request_json(
                f"https://{registry}/v2/{repository}/manifests/{selected}",
                headers=manifest_headers,
                allow_404=False,
                label=f"OCI manifest {registry}/{repository}@{selected}",
            )
            if not isinstance(manifest, dict):
                raise RuntimeError(f"unexpected OCI manifest payload for {selected}")

        config_obj = manifest.get("config")
        cfg_digest = config_obj.get("digest") if isinstance(config_obj, dict) else None
        if not isinstance(cfg_digest, str) or not cfg_digest:
            raise RuntimeError(f"missing config digest in OCI manifest for {image}")

        cfg = self._request_json(
            f"https://{registry}/v2/{repository}/blobs/{cfg_digest}",
            headers={
                "Accept": "application/json",
                "Authorization": f"Bearer {pull_token}",
                "User-Agent": "backshop-ci",
            },
            allow_404=False,
            label=f"OCI config blob {cfg_digest}",
        )
        if not isinstance(cfg, dict):
            raise RuntimeError(f"unexpected OCI config payload for {image}")
        inner = cfg.get("config")
        labels = inner.get("Labels") if isinstance(inner, dict) else None
        if labels is None:
            return {}
        if not isinstance(labels, dict):
            raise RuntimeError(f"unexpected OCI config Labels payload for {image}")
        return {str(k): str(v) for k, v in labels.items()}


def _unique_valid_shas(*candidates: str | None) -> list[str]:
    result: list[str] = []
    seen: set[str] = set()
    for raw in candidates:
        if raw and SHA_RE.match(raw):
            norm = raw.lower()
            if norm not in seen:
                seen.add(norm)
                result.append(norm)
    return result


def evaluate_freshness(
    client: GitHubClientProtocol,
    *,
    repo: str,
    release_tag: str,
    run_id: int,
    run_attempt: int,
    sha: str,
    ref: str,
    default_branch: str = "main",
) -> FreshnessDecision:
    current_rid = _validate_positive_int("run_id", run_id)
    current_ra = _validate_positive_int("run_attempt", run_attempt)
    current_sha = _validate_sha("sha", sha)

    existing_release = client.get_release_by_tag(repo, release_tag)
    existing_tag_sha = client.get_tag_commit_sha(repo, release_tag)
    existing_meta = parse_metadata(existing_release.get("body") if existing_release else None)

    existing_rid = _parse_optional_positive_int(existing_meta.get("run_id"))
    existing_ra = _parse_optional_positive_int(existing_meta.get("run_attempt"))

    if existing_rid is not None:
        if current_rid < existing_rid:
            reason = (
                f"existing release {release_tag} was published by newer run_id={existing_rid} "
                f"(current run_id={current_rid})"
            )
            return FreshnessDecision(
                should_publish=False,
                make_latest=False,
                reason=reason,
                latest_reason=reason,
            )
        if current_rid == existing_rid and existing_ra is not None and current_ra < existing_ra:
            reason = (
                f"existing release {release_tag} was published by newer run_attempt={existing_ra} "
                f"of run_id={existing_rid} (current run_attempt={current_ra})"
            )
            return FreshnessDecision(
                should_publish=False,
                make_latest=False,
                reason=reason,
                latest_reason=reason,
            )

    for ref_sha in _unique_valid_shas(existing_meta.get("repo_sha"), existing_tag_sha):
        status = client.compare_commits(repo, ref_sha, current_sha)
        if status == "behind":
            reason = (
                f"current commit {current_sha[:12]} is behind existing {release_tag} "
                f"commit {ref_sha[:12]}"
            )
            return FreshnessDecision(
                should_publish=False,
                make_latest=False,
                reason=reason,
                latest_reason=reason,
            )

    eligible_for_latest = ref == f"refs/heads/{default_branch}" or ref.startswith("refs/tags/v")
    if not eligible_for_latest:
        latest_reason = f"ref {ref} is not default branch refs/heads/{default_branch} or a v* tag"
        return FreshnessDecision(
            should_publish=True,
            make_latest=False,
            reason=f"ok to publish {release_tag}",
            latest_reason=latest_reason,
        )

    latest_release = client.get_latest_release(repo)
    if latest_release is None:
        return FreshnessDecision(
            should_publish=True,
            make_latest=True,
            reason=f"ok to publish {release_tag}",
            latest_reason="no existing Latest release",
        )

    latest_tag = latest_release.get("tag_name")
    if latest_tag == release_tag:
        return FreshnessDecision(
            should_publish=True,
            make_latest=True,
            reason=f"ok to publish {release_tag}",
            latest_reason=f"{release_tag} is already the Latest release",
        )

    latest_meta = parse_metadata(latest_release.get("body"))
    latest_rid = _parse_optional_positive_int(latest_meta.get("run_id"))
    if latest_rid is not None and current_rid < latest_rid:
        latest_reason = (
            f"existing Latest release {latest_tag} was published by newer run_id={latest_rid} "
            f"(current run_id={current_rid})"
        )
        return FreshnessDecision(
            should_publish=True,
            make_latest=False,
            reason=f"ok to publish {release_tag}",
            latest_reason=latest_reason,
        )

    latest_tag_sha = client.get_tag_commit_sha(repo, latest_tag) if isinstance(latest_tag, str) and latest_tag else None
    for latest_sha in _unique_valid_shas(latest_meta.get("repo_sha"), latest_tag_sha):
        status = client.compare_commits(repo, latest_sha, current_sha)
        if status == "behind":
            latest_reason = (
                f"current commit {current_sha[:12]} is behind existing Latest release {latest_tag} "
                f"commit {latest_sha[:12]}"
            )
            return FreshnessDecision(
                should_publish=True,
                make_latest=False,
                reason=f"ok to publish {release_tag}",
                latest_reason=latest_reason,
            )

    return FreshnessDecision(
        should_publish=True,
        make_latest=True,
        reason=f"ok to publish {release_tag}",
        latest_reason=f"ok to set {release_tag} as Latest",
    )


def evaluate_oci_freshness(
    client: OCIClientProtocol,
    *,
    repo: str,
    image: str,
    run_id: int,
    run_attempt: int,
    sha: str,
) -> OCIPushDecision:
    current_rid = _validate_positive_int("run_id", run_id)
    current_ra = _validate_positive_int("run_attempt", run_attempt)
    current_sha = _validate_sha("sha", sha)

    labels = client.get_oci_image_labels(image)
    if labels is None:
        return OCIPushDecision(should_push=True, reason=f"{image} does not exist yet")

    existing_rid = _parse_optional_positive_int(labels.get(LABEL_RUN_ID))
    existing_ra = _parse_optional_positive_int(labels.get(LABEL_RUN_ATTEMPT))
    existing_sha_raw = labels.get(LABEL_REPO_SHA)

    if existing_rid is not None:
        if current_rid < existing_rid:
            return OCIPushDecision(
                should_push=False,
                reason=(
                    f"existing {image} was pushed by newer run_id={existing_rid} "
                    f"(current run_id={current_rid})"
                ),
            )
        if current_rid == existing_rid and existing_ra is not None and current_ra < existing_ra:
            return OCIPushDecision(
                should_push=False,
                reason=(
                    f"existing {image} was pushed by newer run_attempt={existing_ra} "
                    f"of run_id={existing_rid} (current run_attempt={current_ra})"
                ),
            )

    if existing_sha_raw and SHA_RE.match(existing_sha_raw):
        existing_sha = existing_sha_raw.lower()
        status = client.compare_commits(repo, existing_sha, current_sha)
        if status == "behind":
            return OCIPushDecision(
                should_push=False,
                reason=(
                    f"current commit {current_sha[:12]} is behind existing {image} "
                    f"commit {existing_sha[:12]}"
                ),
            )

    return OCIPushDecision(should_push=True, reason=f"ok to push {image}")


def _write_github_output(path: str | None, decision: FreshnessDecision) -> None:
    if not path:
        return
    with open(path, "a", encoding="utf-8") as fh:
        fh.write(f"should_publish={'true' if decision.should_publish else 'false'}\n")
        fh.write(f"make_latest={'true' if decision.make_latest else 'false'}\n")
        fh.write(f"reason={_sanitize_line(decision.reason)}\n")


def _append_step_summary(path: str | None, lines: list[str]) -> None:
    if not path:
        return
    with open(path, "a", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--mode",
        required=True,
        choices=("format-metadata", "release", "oci-push"),
    )
    parser.add_argument("--repo")
    parser.add_argument("--release-tag")
    parser.add_argument("--image")
    parser.add_argument("--run-id", type=int)
    parser.add_argument("--run-attempt", type=int)
    parser.add_argument("--sha")
    parser.add_argument("--ref")
    parser.add_argument("--default-branch", default="main")
    parser.add_argument("--api-url", default=os.environ.get("GITHUB_API_URL", "https://api.github.com"))
    parser.add_argument("--github-output", default=os.environ.get("GITHUB_OUTPUT"))
    parser.add_argument("--step-summary", default=os.environ.get("GITHUB_STEP_SUMMARY"))
    return parser


def _require_args(args: argparse.Namespace, *fields: str) -> None:
    for field in fields:
        if getattr(args, field) is None:
            raise ValueError(f"--{field.replace('_', '-')} is required for --mode {args.mode}")


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    try:
        if args.mode == "format-metadata":
            _require_args(args, "run_id", "run_attempt", "sha")
            print(format_metadata(args.run_id, args.run_attempt, args.sha))
            return 0

        token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or ""
        if not token:
            raise ValueError("GH_TOKEN or GITHUB_TOKEN must be set")

        client = GitHubAPIClient(token=token, api_url=args.api_url)

        if args.mode == "release":
            _require_args(args, "repo", "release_tag", "run_id", "run_attempt", "sha", "ref")
            decision = evaluate_freshness(
                client,
                repo=args.repo,
                release_tag=args.release_tag,
                run_id=args.run_id,
                run_attempt=args.run_attempt,
                sha=args.sha,
                ref=args.ref,
                default_branch=args.default_branch,
            )
            _write_github_output(args.github_output, decision)

            if not decision.should_publish:
                msg = _sanitize_line(decision.reason)
                print(f"::warning::Skipping release for {args.release_tag}: {msg}")
                _append_step_summary(
                    args.step_summary,
                    [
                        "### Release skipped",
                        "",
                        f"- Tag: `{args.release_tag}`",
                        f"- Reason: {msg}",
                    ],
                )
            elif not decision.make_latest:
                msg = _sanitize_line(decision.latest_reason)
                print(f"info: publishing {args.release_tag} with make_latest=false: {msg}")
                _append_step_summary(
                    args.step_summary,
                    [
                        "### Release Latest pointer preserved",
                        "",
                        f"- Tag: `{args.release_tag}`",
                        f"- `make_latest=false`: {msg}",
                    ],
                )
            else:
                print(f"ok (release): {args.release_tag} should_publish=true make_latest=true")
            return 0

        if args.mode == "oci-push":
            _require_args(args, "repo", "image", "run_id", "run_attempt", "sha")
            oci_decision = evaluate_oci_freshness(
                client,
                repo=args.repo,
                image=args.image,
                run_id=args.run_id,
                run_attempt=args.run_attempt,
                sha=args.sha,
            )
            if oci_decision.should_push:
                print(f"ok (oci-push): {oci_decision.reason}")
                return 0
            msg = _sanitize_line(oci_decision.reason)
            print(f"::warning::Skipping stale OCI push for {args.image}: {msg}")
            _append_step_summary(
                args.step_summary,
                [
                    "### OCI push skipped",
                    "",
                    f"- Image: `{args.image}`",
                    f"- Reason: {msg}",
                ],
            )
            return 2

        raise ValueError(f"unsupported mode: {args.mode}")
    except Exception as exc:  # noqa: BLE001 - fail closed with clear CI annotation
        err = _sanitize_line(str(exc))
        print(f"::error::Release freshness check failed: {err}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
