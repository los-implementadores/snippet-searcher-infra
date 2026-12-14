import importlib.util
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("deploy", Path(__file__).parents[1] / "deploy.py")
deploy = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(deploy)


class ReleaseBoundaryTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.base = Path(self.temporary.name)
        self.source = self.base / "source"
        self.target = self.base / "target"
        self.source.mkdir()
        self.target.mkdir()
        for name in deploy.FILES:
            path = self.source / name
            path.parent.mkdir(exist_ok=True)
            path.write_text("reviewed release\n")

    def snapshot(self):
        deploy.snapshot(self.source, self.target, os.getuid())

    def test_copies_only_allowlisted_files(self):
        (self.source / "env").mkdir()
        (self.source / "env/dev.env").write_text("never upload this")
        self.snapshot()
        self.assertEqual({p.relative_to(self.target).as_posix() for p in self.target.rglob("*") if p.is_file()},
                         set(deploy.FILES))
        self.assertEqual((self.target / "deploy.sh").stat().st_mode & 0o777, 0o600)

    def test_rejects_symlink_file(self):
        path = self.source / "deploy.sh"
        path.unlink()
        path.symlink_to("/etc/passwd")
        with self.assertRaises(OSError):
            self.snapshot()

    def test_rejects_symlink_directory(self):
        (self.source / "nginx").rename(self.source / "original")
        (self.source / "nginx").symlink_to(self.source / "original")
        with self.assertRaises(OSError):
            self.snapshot()

    def test_rejects_symlink_parent(self):
        alias = self.base / "alias"
        alias.symlink_to(self.source)
        with self.assertRaises(OSError):
            deploy.snapshot(alias, self.target, os.getuid())

    def test_rejects_hardlink(self):
        os.link(self.source / "deploy.sh", self.source / "copy")
        with self.assertRaisesRegex(ValueError, "hard link"):
            self.snapshot()

    def test_rejects_wrong_owner(self):
        with self.assertRaisesRegex(ValueError, "wrong owner"):
            deploy.snapshot(self.source, self.target, os.getuid() + 1)

    def test_rejects_fifo_without_blocking(self):
        (self.source / "deploy.sh").unlink()
        os.mkfifo(self.source / "deploy.sh")
        with self.assertRaisesRegex(ValueError, "non-regular"):
            self.snapshot()

    def test_rejects_oversized_file(self):
        (self.source / "deploy.sh").write_bytes(b"x" * (1024 * 1024 + 1))
        with self.assertRaisesRegex(ValueError, "too large"):
            self.snapshot()

    def test_rejects_parent_traversal(self):
        with self.assertRaisesRegex(ValueError, "Invalid absolute path"):
            deploy.open_directory(self.source / "..")


class DeploymentTest(unittest.TestCase):
    def setUp(self):
        self.expected = {v[0]: "ghcr.io/los-implementadores/" + v[1] + "@sha256:" + "a" * 64
                         for v in deploy.IMAGES.values()}
        names = list(deploy.IMAGES) + ["nginx", "certbot", "asset-service", "redis", "azurite",
                                      "snippets-db", "printscript-db", "permissions-db"]
        self.services = [{"ID": name, "Spec": {"Name": "snippet-searcher_" + name,
                         "Mode": {"Replicated": {"Replicas": 1}}, "TaskTemplate": {"ContainerSpec": {
                             "Image": self.expected[deploy.IMAGES[name][0]] if name in deploy.IMAGES else "upstream"}}}}
                         for name in names]
        self.tasks = [{"ServiceID": name, "DesiredState": "running", "Status": {
            "State": "running", "ContainerStatus": {"ContainerID": name}}} for name in names]
        self.containers = {name: {"State": {"Running": True, "Health": {"Status": "healthy"}}}
                           for name in names}

    def ready(self):
        return deploy.converged(self.services, self.tasks, self.expected, self.containers)

    def test_all_replicas_healthy(self):
        self.assertTrue(self.ready())

    def test_starting_healthcheck_is_not_success(self):
        self.containers["snippets"]["State"]["Health"]["Status"] = "starting"
        self.assertFalse(self.ready())

    def test_missing_container_is_not_success(self):
        self.containers.pop("snippets")
        self.assertFalse(self.ready())

    def test_missing_replica_is_not_success(self):
        self.tasks.pop()
        self.assertFalse(self.ready())

    def test_rollback_and_paused_fail(self):
        for state in ("paused", "rollback_started", "rollback_paused", "rollback_completed"):
            with self.subTest(state=state):
                self.services[0]["UpdateStatus"] = {"State": state}
                with self.assertRaisesRegex(ValueError, "rolled back"):
                    self.ready()

    def test_wrong_digest_fails(self):
        self.services[0]["Spec"]["TaskTemplate"]["ContainerSpec"]["Image"] = "old-image"
        with self.assertRaisesRegex(ValueError, "requested digest"):
            self.ready()

    def test_missing_service_fails(self):
        self.services.pop()
        with self.assertRaisesRegex(ValueError, "12 stack services"):
            self.ready()

    def test_docker_uses_only_root_credentials(self):
        with patch.dict(os.environ, {"DOCKER_HOST": "tcp://attacker", "BASH_ENV": "/tmp/evil"}):
            environment = deploy.clean_env()
        self.assertNotIn("DOCKER_HOST", environment)
        self.assertNotIn("BASH_ENV", environment)
        self.assertEqual(environment["DOCKER_CONFIG"], "/root/.docker")

    def test_prod_rejected_before_accessing_system(self):
        with patch.object(deploy.os, "geteuid", return_value=0), patch.object(deploy.sys, "argv", ["wrapper", "/x", "prod"]):
            with self.assertRaisesRegex(ValueError, "Usage"):
                deploy.main()

    def test_prod_vm_rejects_dev_before_accessing_account(self):
        with patch.object(deploy.os, "geteuid", return_value=0), patch.object(deploy, "configured_environment", return_value="prod"), patch.object(deploy.sys, "argv", ["wrapper", "/x", "dev"]), patch.object(deploy.pwd, "getpwnam") as account:
            with self.assertRaisesRegex(ValueError, "Usage"):
                deploy.main()
            account.assert_not_called()

    def test_prod_resolves_only_production_tags(self):
        responses = []
        for variable, package in deploy.IMAGES.values():
            responses.extend(["", '["' + self.expected[variable] + '"]'])
        with patch.object(deploy, "run", side_effect=responses) as run:
            self.assertEqual(deploy.resolve_images("prod"), self.expected)
        pulls = [call.args for call in run.call_args_list if "pull" in call.args]
        self.assertEqual(len(pulls), 4)
        self.assertTrue(all(call[-1].endswith(":prod") for call in pulls))

    def test_resolve_uses_dev_and_validated_digests(self):
        responses = []
        for variable, package in deploy.IMAGES.values():
            responses.extend(["", '["' + self.expected[variable] + '"]'])
        with patch.object(deploy, "run", side_effect=responses) as run:
            self.assertEqual(deploy.resolve_images(), self.expected)
        pulls = [call.args for call in run.call_args_list if "pull" in call.args]
        self.assertEqual(len(pulls), 4)
        self.assertTrue(all(call[-1].endswith(":dev") for call in pulls))

    def test_missing_digest_aborts_before_deploy(self):
        with patch.object(deploy, "run", side_effect=["", "[]"]):
            with self.assertRaisesRegex(ValueError, "immutable digest"):
                deploy.resolve_images()


if __name__ == "__main__":
    unittest.main()
