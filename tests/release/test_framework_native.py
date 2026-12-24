"""Offline checks for the public deployment workflow and recovery safety."""
import contextlib
import importlib.util
import json
import os
from pathlib import Path
import ssl
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch, MagicMock

ROOT = Path(__file__).resolve().parents[2]
LIB = ROOT / 'scripts' / 'lib'
sys.path.insert(0, str(LIB))
import cluster_session as guard
from keycloak_admin import AdminSession
import bootstrap_openbao

spec = importlib.util.spec_from_file_location('public_config', ROOT/'scripts/configure-datamesh.py')
config = importlib.util.module_from_spec(spec)
spec.loader.exec_module(config)


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name).resolve()/'recovery.json'

    def write_recovery(self):
        self.path.write_text(json.dumps({'root_token':'synthetic-test-token',
                                         'unseal_keys_b64':['a','b','c']}))
        self.path.chmod(0o600)

    def test_new_binding_resume_and_foreign_cluster(self):
        self.assertEqual(guard.recovery_path(self.path, 'cluster-a', create_binding=True), self.path)
        binding = self.path.with_name(self.path.name+'.cluster-id')
        self.assertEqual(binding.stat().st_mode & 0o777, 0o600)
        self.write_recovery()
        self.assertEqual(guard.recovery_path(self.path, 'cluster-a'), self.path)
        with self.assertRaisesRegex(RuntimeError,'another OpenShift cluster'):
            guard.recovery_path(self.path, 'cluster-b', create_binding=True)

    def test_never_adopt_unbound_existing_file(self):
        self.write_recovery()
        with self.assertRaisesRegex(RuntimeError,'no installer cluster binding'):
            guard.recovery_path(self.path, 'cluster-a', create_binding=True)

    def test_never_reinitialize_incomplete_json(self):
        guard.recovery_path(self.path, 'cluster-a', create_binding=True)
        self.path.touch(mode=0o600)
        with self.assertRaisesRegex(RuntimeError,'incomplete'):
            guard.recovery_path(self.path, 'cluster-a', create_binding=True)

    def test_reject_symlink(self):
        self.path.symlink_to(Path(self.tmp.name)/'not-present')
        with self.assertRaisesRegex(RuntimeError,'symlink'):
            guard.recovery_path(self.path,'cluster-a',create_binding=True)

    def test_reject_public_permissions(self):
        guard.recovery_path(self.path,'cluster-a',create_binding=True)
        self.write_recovery()
        self.path.chmod(0o644)
        with self.assertRaisesRegex(RuntimeError,'private regular file'):
            guard.recovery_path(self.path,'cluster-a')

    def test_reject_inside_repo(self):
        with self.assertRaisesRegex(RuntimeError,'outside the Git repository'):
            guard.recovery_path(self.path,'cluster-a',create_binding=True,repo=self.tmp.name)

    def test_requires_initialized_recovery_for_configuration(self):
        guard.recovery_path(self.path,'cluster-a',create_binding=True)
        with self.assertRaisesRegex(RuntimeError,'does not exist'):
            guard.recovery_path(self.path,'cluster-a')


class PatternTests(unittest.TestCase):
    @patch.object(guard,'optional_json',return_value={True: True})
    @patch.object(guard,'oc_json')
    def test_native_pattern_variants(self, get, optional):
        good={'metadata':{'name':'datamesh'},'spec':{'variant':'standalone'}}
        get.return_value={'items':[good]}
        self.assertEqual(guard.require_pattern()['mode'], 'standalone')
        get.return_value={'items':[dict(good,spec={'variant':'hub'})]}
        self.assertIn('acm',guard.require_pattern()['apps'])
        for bad in ([], [dict(good,spec={'variant':'unknown'})],
                    [dict(good,metadata={'name':'datamesh','deletionTimestamp':'2026-01-01'})],
                    [good,good]):
            get.return_value={'items':bad}
            with self.assertRaises(RuntimeError):
                guard.require_pattern()

    def test_absolute_keycloak_url_is_rejected_before_network(self):
        admin=AdminSession('https://sso.example.invalid',ssl.create_default_context())
        with self.assertRaisesRegex(ValueError,'origin-relative'):
            admin.request('GET','https://sso.example.invalid/admin/realms')


class WorkflowTests(unittest.TestCase):
    @staticmethod
    @contextlib.contextmanager
    def cluster():
        yield 'apps.example.invalid','cluster-a'

    def test_bootstrap_calls_only_initialization(self):
        with patch.object(bootstrap_openbao,'pinned_cluster',self.cluster), \
             patch.object(bootstrap_openbao,'require_pattern'), \
             patch.object(bootstrap_openbao,'recovery_path',return_value=Path('/tmp/private/recovery.json')), \
             patch.object(bootstrap_openbao,'wait_resource'), \
             patch.object(bootstrap_openbao,'require_unsealed'), \
             patch.object(bootstrap_openbao.subprocess,'run',return_value=MagicMock(returncode=0)) as run, \
             patch.object(sys,'argv',['bootstrap_openbao.py','/tmp/private/recovery.json']):
            bootstrap_openbao.main()
        commands=[c.args[0] for c in run.call_args_list]
        self.assertEqual([Path(c[1]).name for c in commands],
                         ['openbao-bootstrap.sh','openbao-configure.sh'])

    def test_configuration_runs_keycloak_before_apps(self):
        with patch.object(config,'pinned_cluster',self.cluster), \
             patch.object(config,'require_pattern'), \
             patch.object(config,'recovery_path',return_value=Path('/tmp/private/recovery.json')), \
             patch.object(config,'require_unsealed'), \
             patch.object(config,'wait_resource'), \
             patch.object(config.subprocess,'run') as run, \
             patch.object(sys,'argv',['configure-datamesh.py','/tmp/private/recovery.json','--demo-users']):
            config.main()
        commands=[c.args[0] for c in run.call_args_list]
        python_commands=[c for c in commands if c[0]==sys.executable]
        self.assertEqual([Path(c[1]).name for c in python_commands],
                         ['bootstrap-keycloak-infrastructure.py','configure-applications.py'])
        self.assertIn('--demo-users',python_commands[1])
        self.assertIn('apps.example.invalid',python_commands[1])

    def test_configuration_stops_before_mutations_if_recovery_rejected(self):
        with patch.object(config,'pinned_cluster',self.cluster), \
             patch.object(config,'require_pattern'), \
             patch.object(config,'recovery_path',side_effect=RuntimeError('foreign binding')), \
             patch.object(config.subprocess,'run') as run, \
             patch.object(sys,'argv',['configure-datamesh.py','/tmp/private/recovery.json']):
            with self.assertRaisesRegex(RuntimeError,'foreign binding'):
                config.main()
            run.assert_not_called()

    def test_public_scripts_and_no_deploy_wrappers(self):
        scripts=ROOT/'scripts'
        public={p.name for p in scripts.iterdir() if p.is_file() and p.suffix in ('.sh','.py')}
        self.assertTrue({'bootstrap-openbao.sh','configure-datamesh.py','validate-pattern.sh'} <= public)
        self.assertFalse({'install-datamesh.sh','deploy-datamesh.sh','deploy-openbao.sh'} & public)
        for path in scripts.rglob('*'):
            if path.suffix in ('.sh','.py'):
                self.assertNotIn('make operator-deploy',path.read_text(),str(path))
        self.assertIn('root = \'/admin/realms/data-product-hub\'',
                      (LIB/'provision-datamesh-sso.py').read_text())

    def test_public_help_without_cluster(self):
        for command in (['bash','scripts/bootstrap-openbao.sh','--help'],
                        [sys.executable,'scripts/configure-datamesh.py','--help'],
                        ['bash','scripts/validate-pattern.sh','--help']):
            result=subprocess.run(command,cwd=ROOT,text=True,capture_output=True)
            self.assertEqual(result.returncode,0,result.stderr)


if __name__ == '__main__':
    unittest.main()
