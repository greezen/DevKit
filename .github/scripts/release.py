"""Attach the four native installers from one build of the release's exact commit."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
from urllib.parse import quote

REPO = os.environ["GITHUB_REPOSITORY"]


def api(path):
    return json.loads(subprocess.check_output(["gh", "api", f"repos/{REPO}/{path}"], text=True))


def gh(*args):
    subprocess.run(["gh", *args, "--repo", REPO], check=True)


def release_for_tag(tag):
    # gh also looks up drafts that are not yet visible at the public REST tag URL.
    result = subprocess.run(
        ["gh", "release", "view", tag, "--repo", REPO, "--json", "assets,isDraft"],
        capture_output=True, text=True,
    )
    if result.returncode and result.stderr.strip() == "release not found":
        return None
    if result.returncode:
        raise RuntimeError(result.stderr.strip())
    return json.loads(result.stdout)


def build_for_commit(sha, platforms):
    runs = api(f"actions/workflows/desktop.yml/runs?event=push&status=success&head_sha={sha}&per_page=100")
    # Prefer the first still-available complete build, so retries reuse the same binaries.
    for run in sorted(runs["workflow_runs"], key=lambda item: item["id"]):
        if run["head_sha"] != sha or run["head_repository"]["full_name"] != REPO:
            continue
        artifacts = api(f"actions/runs/{run['id']}/artifacts")["artifacts"]
        available = {item["name"] for item in artifacts if not item["expired"] and item["size_in_bytes"]}
        if set(platforms) <= available:
            return run["id"]
    raise RuntimeError(f"No complete, unexpired Desktop packages build for {sha}")


def main():
    version = json.loads(Path("src-tauri/tauri.conf.json").read_text())["version"]
    tag = "v" + version
    tagged = os.environ["GITHUB_REF_TYPE"] == "tag"
    if tagged and os.environ["GITHUB_REF_NAME"] != tag:
        raise ValueError(f"Expected tag {tag} for the app version")
    release = release_for_tag(tag)
    if not tagged and not release:
        print(f"No existing release {tag} to update")
        return

    files = {
        "DevKit-windows-x64": f"DevKit_{version}_x64-setup.exe",
        "DevKit-linux-x64": f"DevKit_{version}_amd64.deb",
        "DevKit-macos-arm64": f"DevKit_{version}_aarch64.dmg",
        "DevKit-macos-x64": f"DevKit_{version}_x64.dmg",
    }
    existing = {a["name"]: a for a in (release or {}).get("assets", [])}
    if not tagged and release and not release["isDraft"] and all(
        name in existing and existing[name]["state"] == "uploaded" and existing[name]["size"] > 0
        for name in files.values()
    ):
        print(f"{tag} already has all four installers")
        return

    sha = api("commits/" + quote("refs/tags/" + tag, safe=""))["sha"]
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if tagged and head != sha:
        raise ValueError(f"Tag {tag} no longer points to the checked-out commit")
    run_id = os.environ["GITHUB_RUN_ID"] if sha == head else build_for_commit(sha, files)
    print(f"Publishing {tag} at {sha} from build {run_id}", flush=True)

    with tempfile.TemporaryDirectory() as directory:
        gh("run", "download", str(run_id), "--pattern", "DevKit-*", "--dir", directory)
        paths = [Path(directory, platform, name) for platform, name in files.items()]
        digests = {}
        for path in paths:
            if path.stat().st_size == 0:
                raise ValueError(f"Empty installer: {path.name}")
            with path.open("rb") as installer:
                digests[path.name] = "sha256:" + hashlib.file_digest(installer, "sha256").hexdigest()
        for name, digest in digests.items():
            if name in existing and existing[name].get("digest") != digest:
                raise ValueError(f"Existing asset differs from build {run_id}: {name}")
        if not release:
            flags = ["--prerelease"] if "-" in version else []
            notes = Path("docs/releases", f"{tag}.md")
            notes_args = ["--notes-file", str(notes)] if notes.is_file() else ["--notes", "在 Assets 中下载对应平台的安装包。"]
            gh("release", "create", tag, "--verify-tag", "--draft", "--title", f"DevKit {tag}",
               *notes_args, *flags)
        for path in paths:
            if path.name not in existing:
                gh("release", "upload", tag, str(path))
        uploaded = {a["name"]: a for a in release_for_tag(tag)["assets"]}
        for name, digest in digests.items():
            if uploaded[name]["state"] != "uploaded" or uploaded[name]["digest"] != digest:
                raise ValueError(f"Upload verification failed: {name}")
        if tagged and (not release or release["isDraft"]):
            gh("release", "edit", tag, "--draft=false")


if __name__ == "__main__":
    main()
