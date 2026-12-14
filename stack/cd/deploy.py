#!/usr/bin/python3 -I
"""Root-owned per-VM deployment entry point. Install with install.sh; never run from uploads."""

import fcntl
import json
import os
from pathlib import Path
import pwd
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time

FILES = (
    "deploy.sh", "docker-stack.yml", "secrets-env.sh",
    "nginx/entrypoint.sh", "nginx/http.conf.template", "nginx/https.conf.template",
    "certbot/entrypoint.sh",
)
IMAGES = {
    "ui": ("UI_IMAGE", "snippet-searcher-ui"),
    "snippets": ("SNIPPETS_IMAGE", "snippet-searcher-snippets-service"),
    "printscript": ("PRINTSCRIPT_IMAGE", "snippet-searcher-printscript-service"),
    "permissions": ("PERMISSIONS_IMAGE", "snippet-searcher-permissions-service"),
}
STATE = Path("/var/lib/snippet-searcher-cd")
CONFIG_DIRECTORY = Path("/etc/snippet-searcher")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def open_directory(path):
    """Walk from / without following symlinks, including intermediate components."""
    path = Path(path)
    require(path.is_absolute() and ".." not in path.parts, "Invalid absolute path")
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for part in path.parts[1:]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = child
        return fd
    except BaseException:
        os.close(fd)
        raise


def read_regular(directory, relative, uid):
    """Read only bounded, singly linked files belonging to the expected owner."""
    parts = Path(relative).parts
    require(parts and all(p not in ("..", "/") for p in parts), "Invalid file path")
    fd = os.dup(directory)
    try:
        for part in parts[:-1]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            os.close(fd)
            fd = child
        source = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
        with os.fdopen(source, "rb") as stream:
            info = os.fstat(stream.fileno())
            require(stat.S_ISREG(info.st_mode), "Release contains a non-regular file")
            require(info.st_uid == uid and info.st_nlink == 1, "Unexpected file owner or hard link")
            if uid == 0:
                require(not info.st_mode & 0o022, "Root configuration is writable by another user")
            data = stream.read(1024 * 1024 + 1)
            require(len(data) <= 1024 * 1024, "Release file too large")
            return data
    finally:
        os.close(fd)


def snapshot(source, destination, uid):
    fd = open_directory(source)
    try:
        require(os.fstat(fd).st_uid == uid, "Release directory has wrong owner")
        for name in FILES:
            data = read_regular(fd, name, uid)
            target = destination / name
            target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            target.write_bytes(data)
            target.chmod(0o600)
    finally:
        os.close(fd)


def run(*args, env=None):
    # Do not inherit sudo caller's DOCKER_HOST/CONTEXT, PATH, BASH_ENV or Python settings.
    result = subprocess.run(args, env=env or clean_env(), capture_output=True, text=True,
                            check=False, timeout=300)
    require(result.returncode == 0, f"Command failed: {args[0]} {args[1]} (exit {result.returncode})")
    return result.stdout.strip()


def clean_env():
    return {"PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "HOME": "/root",
            "DOCKER_CONFIG": "/root/.docker", "LANG": "C.UTF-8"}


def configured_environment():
    # Backwards compatibility for the existing dev installation.
    try:
        directory = open_directory(CONFIG_DIRECTORY)
    except FileNotFoundError:
        return "dev"
    try:
        try:
            value = read_regular(directory, "environment", 0).decode().strip()
        except FileNotFoundError:
            return "dev"
    finally:
        os.close(directory)
    require(value in ("dev", "prod"), "Invalid installed environment")
    return value


def resolve_images(env_name="dev"):
    result = {}
    for service, (variable, package) in IMAGES.items():
        repository = f"ghcr.io/los-implementadores/{package}"
        tag = f"{repository}:{env_name}"
        run("/usr/bin/docker", "pull", tag)
        digests = json.loads(run("/usr/bin/docker", "image", "inspect", tag,
                                 "--format", "{{json .RepoDigests}}"))
        pinned = next((d for d in digests if d.startswith(repository + "@sha256:")), "")
        require(re.fullmatch(re.escape(repository) + r"@sha256:[0-9a-f]{64}", pinned),
                f"No immutable digest for {service}")
        result[variable] = pinned
    return result


def converged(services, tasks, expected, containers):
    require(len(services) == 12, "Expected all 12 stack services")
    ready = True
    seen = set()
    for service in services:
        name = service["Spec"]["Name"].removeprefix("snippet-searcher_")
        seen.add(name)
        update = service.get("UpdateStatus", {}).get("State", "")
        require(update not in ("paused", "rollback_started", "rollback_paused", "rollback_completed"),
                f"Service {name} update failed or rolled back")
        if update and update != "completed":
            ready = False
        if name in IMAGES:
            variable = IMAGES[name][0]
            require(service["Spec"]["TaskTemplate"]["ContainerSpec"]["Image"] == expected[variable],
                    f"Service {name} does not use the requested digest")
        replicas = service["Spec"]["Mode"]["Replicated"]["Replicas"]
        current = [t for t in tasks if t["ServiceID"] == service["ID"]
                   and t["DesiredState"] == "running"]
        # Running status alone can precede Docker's first health check. Callers also
        # require a stable window longer than the stack's 30-second update monitor.
        if len(current) != replicas or any(t["Status"]["State"] != "running" for t in current):
            ready = False
        for task in current:
            container_id = task.get("Status", {}).get("ContainerStatus", {}).get("ContainerID")
            container = containers.get(container_id)
            if container is None or not container["State"].get("Running"):
                ready = False
            elif container["State"].get("Health", {}).get("Status", "healthy") != "healthy":
                ready = False
    require(set(IMAGES) <= seen, "Missing application service")
    return ready


def wait_for_stack(expected):
    deadline = time.monotonic() + 600
    stable_since = None
    while time.monotonic() < deadline:
        ids = run("/usr/bin/docker", "service", "ls", "--filter",
                  "label=com.docker.stack.namespace=snippet-searcher", "--quiet").split()
        require(ids, "Stack has no services")
        services = json.loads(run("/usr/bin/docker", "service", "inspect", *ids))
        task_ids = run("/usr/bin/docker", "service", "ps", "--quiet", "--no-trunc",
                       "--filter", "desired-state=running", *ids).split()
        tasks = json.loads(run("/usr/bin/docker", "inspect", "--type", "task", *task_ids)) if task_ids else []
        container_ids = [t.get("Status", {}).get("ContainerStatus", {}).get("ContainerID") for t in tasks]
        container_ids = [cid for cid in container_ids if cid]
        containers = {}
        for cid in container_ids:
            # A task can disappear while Swarm replaces it. Retry the snapshot next poll.
            try:
                container = json.loads(run("/usr/bin/docker", "inspect", "--type", "container", cid))[0]
                containers[cid] = container
            except ValueError:
                pass
        if converged(services, tasks, expected, containers):
            stable_since = stable_since or time.monotonic()
            if time.monotonic() - stable_since >= 45:
                return
        else:
            stable_since = None
        time.sleep(5)
    raise ValueError("Stack did not converge within 10 minutes; inspect services on the VM")


def main():
    require(os.geteuid() == 0, "Must run via sudo")
    env_name = configured_environment()
    require(len(sys.argv) == 3 and sys.argv[2] == env_name, "Usage: snippet-searcher-deploy release-dir " + env_name)
    account = pwd.getpwnam("deploy")
    require(os.environ.get("SUDO_USER") in ("deploy", "root"), "Unexpected sudo caller")
    source = Path(sys.argv[1])
    require(source.parent == Path(account.pw_dir), "Release must be directly under deploy home")
    require(re.fullmatch(r"release-[0-9a-f]{40}", source.name), "Invalid release name")
    STATE.mkdir(mode=0o700, exist_ok=True)
    # Installer owns this directory; deploy cannot replace the lock or staged content.
    with (STATE / "deploy.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        with tempfile.TemporaryDirectory(prefix="release-", dir=STATE) as temporary:
            staged = Path(temporary)
            snapshot(source, staged, account.pw_uid)
            config_dir = open_directory(CONFIG_DIRECTORY)
            try:
                config = read_regular(config_dir, env_name + ".env", 0)
            finally:
                os.close(config_dir)
            (staged / "env").mkdir(mode=0o700)
            (staged / f"env/{env_name}.env").write_bytes(config)
            environment = clean_env()
            environment.update(resolve_images(env_name))
            # deploy.sh sources the root-owned environment configuration, never an uploaded env.
            run("/bin/bash", str(staged / "deploy.sh"), env_name, env=environment)
            wait_for_stack(environment)
            record = {"environment": env_name, "infra": source.name.removeprefix("release-"),
                      "images": {key: environment[key] for key in (v[0] for v in IMAGES.values())}}
            (STATE / "last-success.json").write_text(json.dumps(record, indent=2) + "\n")
            print(f"{env_name} stack converged; release and image digests recorded on the VM.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Deployment failed: {error}", file=sys.stderr)
        sys.exit(1)
