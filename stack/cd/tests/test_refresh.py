import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location('refresh', Path(__file__).parents[1] / 'refresh.py')
refresh = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(refresh)


class RefreshTest(unittest.TestCase):
    def test_only_successful_sha_can_select_release(self):
        self.assertEqual(refresh.release_path({'infra': 'a' * 40}), '/home/deploy/release-' + 'a' * 40)
        for value in ('../../etc', '', None, 123, 'a' * 41):
            with self.subTest(value=value), self.assertRaises(ValueError):
                refresh.release_path({'infra': value})

    def test_waits_until_first_deployment_without_running_anything(self):
        with tempfile.TemporaryDirectory() as directory:
            with patch.object(refresh, 'STATE', Path(directory) / 'missing'), patch.object(refresh.os, 'execve') as execute:
                refresh.main()
                execute.assert_not_called()

    def test_uses_last_successful_stack_and_clean_environment(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory) / 'state.json'
            state.write_text('{"infra": "' + 'a' * 40 + '"}')
            with patch.object(refresh, 'STATE', state), patch.object(refresh.os, 'execve') as execute:
                refresh.main()
                args = execute.call_args.args
                self.assertEqual(args[1][1:], ['/home/deploy/release-' + 'a' * 40, 'dev'])
                self.assertEqual(args[2]['SUDO_USER'], 'root')
                self.assertNotIn('DOCKER_HOST', args[2])

    def test_prod_refresh_preserves_recorded_environment(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory) / 'state.json'
            state.write_text('{"environment":"prod","infra":"' + 'a' * 40 + '"}')
            with patch.object(refresh, 'STATE', state), patch.object(refresh.os, 'execve') as execute:
                refresh.main()
                self.assertEqual(execute.call_args.args[1][-1], 'prod')

    def test_invalid_environment_never_executes_wrapper(self):
        with tempfile.TemporaryDirectory() as directory:
            state = Path(directory) / 'state.json'
            state.write_text('{"environment":"other","infra":"' + 'a' * 40 + '"}')
            with patch.object(refresh, 'STATE', state), patch.object(refresh.os, 'execve') as execute:
                with self.assertRaises(ValueError):
                    refresh.main()
                execute.assert_not_called()


if __name__ == '__main__':
    unittest.main()
