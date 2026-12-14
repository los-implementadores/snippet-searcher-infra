"""Exercise real git archive and the runner script against fake SSH/SCP, never a VM."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

RUNNER = Path(__file__).parents[1] / "run.sh"
FILES = ("deploy.sh", "docker-stack.yml", "secrets-env.sh", "nginx/entrypoint.sh",
         "nginx/http.conf.template", "nginx/https.conf.template", "certbot/entrypoint.sh")


class RunnerTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.base = Path(self.temporary.name)
        self.repo = self.base / "repo"
        self.repo.mkdir()
        for name in FILES + ("env/dev.env", "not-for-upload.secret"):
            path = self.repo / "stack" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(name)
        for args in (("init", "--quiet"), ("add", "."),
                     ("-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                      "-c", "core.hooksPath=/dev/null", "commit", "--quiet", "-m", "fixture")):
            subprocess.run(("git", *args), cwd=self.repo, check=True, capture_output=True)
        self.bin = self.base / "bin"
        self.bin.mkdir()
        fake = '''#!/usr/bin/python3
import json, os, pathlib, sys
args = sys.argv[1:]
assert "StrictHostKeyChecking=yes" in args
assert "BatchMode=yes" in args
record = {"command": pathlib.Path(sys.argv[0]).name}
if record["command"] == "scp":
    directory = pathlib.Path(args[-2])
    record["files"] = sorted(str(p.relative_to(directory)) for p in directory.rglob("*") if p.is_file())
else:
    record["script"] = sys.stdin.read()
with open(os.environ["TEST_LOG"], "a") as log:
    log.write(json.dumps(record) + "\\n")
'''
        for name in ("ssh", "scp"):
            path = self.bin / name
            path.write_text(fake)
            path.chmod(0o755)
        self.log = self.base / "calls.jsonl"
        self.environment = dict(os.environ, PATH=str(self.bin) + ":" + os.environ["PATH"],
                                DEPLOY_HOST="example.invalid", DEPLOY_USER="deploy",
                                DEPLOY_PATH="/home/deploy/snippet-searcher-stack",
                                DEPLOY_SSH_PRIVATE_KEY="fixture-private-key",
                                DEPLOY_KNOWN_HOSTS="fixture-host-key", EVENT_NAME="push",
                                GITHUB_RUN_ID="123", GITHUB_RUN_ATTEMPT="1", TEST_LOG=str(self.log))

    def run_script(self):
        return subprocess.run(("bash", str(RUNNER)), cwd=self.repo, env=self.environment,
                              capture_output=True, text=True, timeout=15)

    def test_packages_only_versioned_allowlist_with_strict_ssh(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        records = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual([r["command"] for r in records], ["ssh", "scp", "ssh"])
        self.assertEqual(records[1]["files"], sorted(FILES))
        self.assertIn("sudo -n /usr/local/sbin/snippet-searcher-deploy", records[2]["script"])
        self.assertNotIn("fixture-private-key", result.stdout + result.stderr)
        self.assertNotIn("fixture-host-key", result.stdout + result.stderr)

    def test_invalid_destination_rejected_before_ssh(self):
        self.environment["DEPLOY_HOST"] = "host;touch /tmp/forbidden"
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertFalse(self.log.exists())

    def test_invalid_environment_rejected_before_ssh(self):
        self.environment["DEPLOY_ENVIRONMENT"] = "other"
        self.assertNotEqual(self.run_script().returncode, 0)
        self.assertFalse(self.log.exists())

    def test_prod_runner_keeps_strict_ssh_and_passes_environment(self):
        self.environment["DEPLOY_ENVIRONMENT"] = "prod"
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        records = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual([r["command"] for r in records], ["ssh", "scp", "ssh"])
        self.assertIn('"$2" "$3"', records[-1]["script"])



if __name__ == "__main__":
    unittest.main()
