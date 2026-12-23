"""Offline regression tests; no cluster access required."""
import io
import json
import pathlib
import ssl
import subprocess
import sys
import unittest
import urllib.error
from unittest.mock import patch

ROOT=pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'scripts'/'lib'))
from keycloak_admin import AdminSession

class Response(io.BytesIO):
    pass

def http_error(code):
    return urllib.error.HTTPError('https://test.invalid', code, 'test', {}, None)

class AdminTests(unittest.TestCase):
    def setUp(self):
        self.ctx=ssl.create_default_context()
        self.session=AdminSession('https://test.invalid',self.ctx,token='expired',
                                  credentials={'username':'admin','password':'private'})

    @patch('urllib.request.urlopen')
    def test_refresh_and_retry_401(self, urlopen):
        urlopen.side_effect=[http_error(401), Response(b'{"access_token":"new"}'), Response(b'{"enabled":true}')]
        self.assertEqual(self.session.request('GET','/admin/realms/demo'), {'enabled':True})
        self.assertEqual(urlopen.call_count,3)
        self.assertEqual(urlopen.call_args.args[0].get_header('Authorization'),'Bearer new')
        self.assertNotIn('private',urlopen.call_args.args[0].full_url)

    @patch('urllib.request.urlopen')
    def test_bounded_retry(self, urlopen):
        urlopen.side_effect=[http_error(401), Response(b'{"access_token":"new"}'), http_error(401)]
        with self.assertRaisesRegex(RuntimeError,'HTTP 401'):
            self.session.request('GET','/admin/realms/demo')
        self.assertEqual(urlopen.call_count,3)

    @patch('urllib.request.urlopen')
    def test_no_retry_403(self,urlopen):
        urlopen.side_effect=http_error(403)
        with self.assertRaisesRegex(RuntimeError,'HTTP 403'):
            self.session.request('GET','/admin/realms/demo')
        self.assertEqual(urlopen.call_count,1)

    @patch('urllib.request.urlopen')
    def test_missing_realm(self,urlopen):
        urlopen.side_effect=http_error(404)
        self.assertIsNone(self.session.request('GET','/admin/realms/demo',missing=True))

    @patch('urllib.request.urlopen')
    def test_token_only_rejected_without_password(self,urlopen):
        urlopen.side_effect=http_error(401)
        session=AdminSession('https://test.invalid',self.ctx,token='expired')
        with self.assertRaisesRegex(RuntimeError,'HTTP 401'):
            session.request('GET','/admin/realms/demo')
        self.assertEqual(urlopen.call_count,1)

    def test_https_only(self):
        for url in ('http://test.invalid','https://user@host','https://host/path'):
            with self.subTest(url=url), self.assertRaises(ValueError):
                AdminSession(url,self.ctx)

class SourceTests(unittest.TestCase):
    def test_catalog_checksums_and_warehouse(self):
        templates=ROOT/'charts/all/datamesh/charts'
        for name in ('coordinator-deployment.yaml','worker-deployment.yaml'):
            self.assertIn('checksum/catalog:',(templates/'trino-cluster/templates'/name).read_text())
        minio=(templates/'minio/templates/minio-deployment.yaml').read_text()
        self.assertIn('mb --ignore-existing local/warehouse',minio)
        self.assertIn('stat local/warehouse',minio)
        self.assertIn('bootstrap-complete',minio)
        self.assertTrue((templates/'jupyter/templates/pvc-jupyter.yaml').read_text().startswith('{{- if .Values.standalone.enabled }}'))
        self.assertFalse((templates/'hive-metastore').exists())

    def test_image_and_storage_defaults_unchanged(self):
        values=(ROOT/'charts/all/datamesh/values.yaml').read_text()
        self.assertIn('datamesh-jupyter-singleuser:7e5',values)
        self.assertIn('size: 50Gi',values)
        self.assertIn('iceberg-rest-catalog-postgres\n    tag: "1.2"', values)

    def test_shell_syntax(self):
        for path in (ROOT/'scripts').rglob('*.sh'):
            subprocess.run(['bash','-n',str(path)],check=True)

    def test_python_syntax(self):
        for path in (ROOT/'scripts').rglob('*.py'):
            compile(path.read_text(),str(path),'exec')

if __name__=='__main__':
    unittest.main()
