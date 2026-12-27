"""Persist each Apple submission in a non-public GitHub release draft."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import uuid

ROOT = Path(__file__).resolve().parents[1]
INFO = plistlib.loads((ROOT / "Info.plist").read_bytes())
VERSION = INFO["CFBundleShortVersionString"]
TAG = "v" + VERSION
ZIP = f"GuoguoKan-{VERSION}-arm64.zip"
MARKER = "TeHaoKan-notary-v1\n"
RELEASES = "repos/{owner}/{repo}/releases"
OUT = Path(os.environ.get("GUOGUOKAN_OUTPUT_DIR", "."))
SHA = os.environ.get("GITHUB_SHA")
NOTES = "支持双向滑动翻页和海岛灯塔欢迎页。适用于 Apple Silicon · macOS 27+。已通过 Apple 公证。"


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def run(*args, data=None, timeout=180):
    return subprocess.run(args, input=data, stdout=subprocess.PIPE,
                          check=True, timeout=timeout).stdout


def api(path, method="GET", **fields):
    args = ["gh", "api", path, "--method", method]
    if fields:
        args += ["--input", "-"]
    result = run(*args, data=json.dumps(fields).encode() if fields else None)
    return json.loads(result) if result else None


def releases():
    pages = run("gh", "api", RELEASES + "?per_page=100", "--paginate", "--slurp")
    return [r for page in json.loads(pages) for r in page]


def state_of(release, *, recover=False):
    body = release.get("body") or ""
    if (not release["draft"] or not body.startswith(MARKER)
            or release["author"]["login"] != "github-actions[bot]"):
        return None
    state = json.loads(body[len(MARKER):])
    if not re.fullmatch(r"v\d+\.\d+\.\d+", state["tag"]):
        return None
    if state["tag"] != release["tag_name"]:
        if not (recover and release["tag_name"].startswith("untagged-")
                and release.get("target_commitish") == state["sha"]
                and release.get("name") == "待公证 " + state["tag"]):
            return None
        # Older draft PATCH requests could reset tag_name to an untagged placeholder.
        # Restore the association only if the original tag still points to that commit.
        commit = api("repos/{owner}/{repo}/commits/" + state["tag"])
        require(commit["sha"] == state["sha"], "版本标签已变化，停止恢复草稿。")
        path = f"{RELEASES}/{release['id']}"
        fresh = api(path)
        require(fresh["draft"] and fresh["body"] == body and fresh["tag_name"] == release["tag_name"],
                "草稿正在变化，稍后再试。")
        # Only restore the existing tag. Reassigning a different workflow's
        # commit from the default branch can require extra token privileges.
        updated = api(path, "PATCH", tag_name=state["tag"], draft=True)
        require(state_of(updated) == state and updated["target_commitish"] == state["sha"],
                "恢复后草稿不匹配。")
    return state


def scan():
    # Dispatch at the tag so the scheduled main-branch job never sees Apple secrets.
    for release in releases():
        state = state_of(release, recover=True)
        if state and state["phase"] in ("staging", "submitting", "pending", "ready"):
            tag = state["tag"]
            if state["phase"] == "ready" and tag == TAG:
                # A previous tag job already stapled, signed and uploaded the
                # final assets. Only finish an interrupted publish, never sign here.
                active = api("repos/{owner}/{repo}/actions/workflows/build.yml/runs"
                             f"?head_sha={state['sha']}&status=in_progress")
                if active["total_count"]:
                    continue
                commit = api("repos/{owner}/{repo}/commits/" + tag)
                require(commit["sha"] == state["sha"] == release.get("target_commitish")
                        and release["name"] == "待公证 " + tag and release["assets"]
                        and all(a["uploader"]["login"] == "github-actions[bot]" for a in release["assets"]),
                        "成品来源不匹配，停止恢复发布。")
                publish(release, state)
                continue
            run("gh", "workflow", "run", "build.yml", "--ref", tag, "-f", "resume=true")
            print("已安排续查", tag)


def current():
    matches = [r for r in releases() if r["tag_name"] == TAG]
    require(len(matches) <= 1, "同一版本存在多个发布记录，停止。")
    return matches[0] if matches else None


def save(release, state):
    updated = api(f"{RELEASES}/{release['id']}", "PATCH", draft=True, tag_name=state["tag"],
                  target_commitish=state["sha"], body=MARKER + json.dumps(state))
    require(state_of(updated) == state, "保存后草稿标签或状态不匹配。")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def apple(command, *values):
    result = run("xcrun", "notarytool", command, *values,
                 *(["--no-wait"] if command == "submit" else []),
                 "--key", os.environ["NOTARY_FILE"], "--key-id", os.environ["NOTARY_KEY_ID"],
                 "--issuer", os.environ["NOTARY_ISSUER"], "--output-format", "json", timeout=600)
    return json.loads(result)


def submit():
    archive = OUT / ZIP
    checksum = digest(archive)
    name = f"submit-{VERSION}-{checksum[:16]}.zip"
    source = OUT / name
    archive.rename(source)
    state = dict(tag=TAG, sha=SHA, phase="staging", archive=name, checksum=checksum)
    release = api(RELEASES, "POST", tag_name=TAG, target_commitish=SHA,
                  draft=True, name="待公证 " + TAG, body=MARKER + json.dumps(state))
    run("gh", "release", "upload", TAG, source)
    return api(f"{RELEASES}/{release['id']}"), state


def original(state):
    name = state["archive"]
    require(re.fullmatch("[0-9a-f]{64}", state["checksum"]) and
            name == f"submit-{VERSION}-{state['checksum'][:16]}.zip", "归档名称不匹配。")
    source = OUT / name
    if not source.exists():
        run("gh", "release", "download", TAG, "--pattern", name, "-D", OUT)
    require(digest(source) == state["checksum"], "公证原包校验失败。")
    return source


def send(release, state):
    source = original(state)
    require(any(a["name"] == state["archive"] and a["size"] == source.stat().st_size
                and a["state"] == "uploaded" and a.get("digest") == "sha256:" + state["checksum"]
                for a in release["assets"]), "原签名包未完整保存，停止送审。")
    state["phase"] = "submitting"
    save(release, state)
    # If Apple accepts the upload but the runner disappears before save(),
    # recover the request by its unique archive name. Never submit on resume.
    state["id"] = apple("submit", source)["id"]
    state["phase"] = "pending"
    save(release, state)


def poll(release, state):
    if state["phase"] == "ready":
        return True
    if state["phase"] == "staging":
        send(release, state)
    if state["phase"] == "submitting":
        matches = [row for row in apple("history")["history"]
                   if row["name"] == state["archive"]]
        require(len(matches) == 1, "尚未找到唯一的原提交，保留草稿，不重复提交。")
        state.update(phase="pending", id=matches[0]["id"])
        save(release, state)
    require(state["phase"] == "pending", "草稿尚未完成上传或公证已拒绝。")
    request = str(uuid.UUID(state["id"]))
    info = apple("info", request)
    require(info["id"] == request and info["name"] == state["archive"], "Apple 记录不匹配。")
    if info["status"] == "In Progress":
        print("Apple 正在处理，草稿已保存，等待下一次 GitHub 续查。")
        return False
    if info["status"] in ("Invalid", "Rejected"):
        state["phase"] = "rejected"
        save(release, state)
    require(info["status"] == "Accepted", "Apple 未通过公证，保留草稿，停止发布。")
    return True


def verify(app):
    run("codesign", "--verify", "--deep", "--strict", app)
    run("xcrun", "stapler", "validate", app)
    run("spctl", "--assess", "--type", "execute", app)
    require(run("lipo", "-archs", app / "Contents/MacOS/GuoguoKan").strip() == b"arm64",
            "架构不匹配。")
    actual = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString", "SUPublicEDKey"):
        require(actual[key] == INFO[key], "应用信息不匹配。")


def prepare(state):
    source = original(state)
    run("ditto", "-x", "-k", source, OUT / "staged")
    app = OUT / "staged/特好看.app"
    run("codesign", "--verify", "--deep", "--strict", app)
    run("xcrun", "stapler", "staple", app)
    final = OUT / ZIP
    run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent", app, final)
    run("ditto", "-x", "-k", final, OUT / "verify")
    verify(OUT / "verify/特好看.app")
    (OUT / "SHA256SUMS.txt").write_text(f"{digest(final)}  {ZIP}\n")


def publish(release, state):
    path = f"{RELEASES}/{release['id']}"
    files = [ZIP, "SHA256SUMS.txt", "appcast.xml"]
    if state["phase"] != "ready":
        require(os.environ.get("SPARKLE_PRIVATE_KEY", "").strip(), "缺少签名密钥。")
        run(sys.executable, ROOT / "Scripts/make_appcast.py")
        run("gh", "release", "upload", TAG, *(OUT / f for f in files), "--clobber")
        state.update(phase="ready", hashes={f: digest(OUT / f) for f in files})
        save(release, state)
    draft = api(path)
    require(state_of(draft) == state, "草稿已变化。")
    assets = {a["name"]: a for a in draft["assets"]}
    for name in files:
        require(name in assets and assets[name].get("digest") == "sha256:" + state["hashes"][name],
                "GitHub 成品校验失败，暂不发布。")
    # Only retire this draft's temporary upload after all three final files match.
    if state["archive"] in assets:
        pending = assets[state["archive"]]
        require(pending.get("digest") == "sha256:" + state["checksum"], "临时包校验失败。")
        api(f"{RELEASES}/assets/{pending['id']}", "DELETE")
    draft = api(path)
    require(state_of(draft) == state and sorted(a["name"] for a in draft["assets"]) == sorted(files)
            and all(a.get("digest") == "sha256:" + state["hashes"][a["name"]] for a in draft["assets"]),
            "发布前草稿校验失败。")
    newer = any(not r["draft"] and not r["prerelease"]
                and re.fullmatch(r"v\d+\.\d+\.\d+", r["tag_name"])
                and tuple(map(int, r["tag_name"][1:].split("."))) > tuple(map(int, VERSION.split(".")))
                for r in releases())
    result = api(path, "PATCH", draft=False, tag_name=TAG, body=NOTES, name="特好看 " + TAG,
                 make_latest="false" if newer else "true")
    require(not result["draft"] and result["tag_name"] == TAG, "发布回读失败。")
    print(TAG, "已通过公证并发布。")


def output(name, value):
    with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
        print(f"{name}={value}", file=stream)


def main(command):
    if command == "scan":
        return scan()
    require(os.environ.get("GITHUB_REF") == "refs/tags/" + TAG and SHA, "版本和标签不匹配。")
    refs = run("git", "ls-remote", "origin", "refs/tags/" + TAG, "refs/tags/" + TAG + "^{}").splitlines()
    require(refs and refs[-1].split()[0].decode() == SHA and
            run("git", "rev-parse", "HEAD").decode().strip() == SHA, "远端标签已变化。")
    release = current()
    if release and not release["draft"]:
        print("已发布，跳过。")
        return
    state = state_of(release) if release else None
    if release:
        require(state and state["sha"] == SHA, "未知草稿或提交不一致，停止。")
    if command == "plan":
        require(release or os.environ.get("RESUME") != "true", "没有可续查的草稿。")
        return output("mode", "resume" if release else "build")
    if command == "poll":
        if not release:
            require(os.environ["MODE"] == "build", "续查时草稿缺失。")
            release, state = submit()
        if poll(release, state):
            if state["phase"] != "ready":
                prepare(state)
            output("publish", "yes")
    elif command == "publish":
        require(state and os.environ["DRAFT_ID"] == str(release["id"]), "发布目标不匹配。")
        publish(release, state)
    else:
        raise SystemExit("未知命令")
    if command == "poll":
        output("id", release["id"])


if __name__ == "__main__":
    main(sys.argv[1])
