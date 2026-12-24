"""Offline safety and manifest checks for R15's existing-hub registration."""
import copy
import json
from pathlib import Path
import shutil
import subprocess
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/'scripts/lib'))
import acm_integration as acm
import cluster_session as guard

REPO = 'https://example.invalid/customer/datamesh.git'
BRANCH = 'release'
DOMAIN = 'apps.example.invalid'
ID = 'cluster-a'
ARGO = 'vp-gitops'


class IntegrationTests(unittest.TestCase):
    def objects(self):
        return acm.desired_objects(REPO, BRANCH, DOMAIN, ID, ARGO)

    def call_register(self, existing=(None,None), check=False, fail_fresh=None):
        with patch.object(acm,'check_capacity_and_version'), \
             patch.object(acm,'validate_existing_hub',return_value=ARGO), \
             patch.object(acm,'published_source',return_value=(REPO,BRANCH)), \
             patch.object(acm,'optional',side_effect=existing), \
             patch.object(acm,'check_fresh',side_effect=fail_fresh), \
             patch.object(acm,'validate_render'), \
             patch.object(acm,'run',return_value='created') as run:
            acm.register(DOMAIN,ID,check_only=check)
            return run.call_args_list

    def test_preflight_has_no_mutations(self):
        self.assertEqual(self.call_register(check=True),[])

    def test_only_create_project_and_root(self):
        calls = self.call_register()
        self.assertEqual(len(calls),4)
        for c in calls:
            self.assertEqual(c.args[:2],('oc','create'))
        self.assertEqual([json.loads(c.kwargs['data'])['kind'] for c in calls],
                         ['AppProject','AppProject','Application','Application'])
        self.assertIn('--dry-run=server',calls[0].args)
        self.assertIn('--dry-run=server',calls[2].args)

    def test_matching_registration_is_noop(self):
        self.assertEqual(self.call_register(existing=self.objects()),[])

    def test_foreign_root_rejected(self):
        project, root = self.objects()
        root['metadata']['annotations']['datamesh.io/cluster-id']='foreign'
        with self.assertRaisesRegex(RuntimeError,'Refusing to adopt'):
            self.call_register(existing=(project,root))

    def test_namespace_collision_stops_registration(self):
        with self.assertRaisesRegex(RuntimeError,'collision'):
            self.call_register(fail_fresh=RuntimeError('collision'))

    def test_project_restricted_and_no_prune(self):
        project, root = self.objects()
        self.assertEqual(project['spec']['sourceRepos'],[REPO])
        self.assertEqual({d['server'] for d in project['spec']['destinations']},{acm.SERVER})
        self.assertNotIn('*',[d['namespace'] for d in project['spec']['destinations']])
        self.assertEqual(root['spec']['source']['path'],'charts/all/datamesh-acm')
        self.assertFalse(root['spec']['syncPolicy']['automated']['prune'])

    def test_exact_local_cluster_required(self):
        local=dict(metadata=dict(name='local-cluster',labels={
            'local-cluster':'true','name':'local-cluster',
            'cluster.open-cluster-management.io/clusterset':'default'}),
            spec=dict(hubAcceptsClient=True),status=dict(conditions=[
                dict(type='ManagedClusterJoined',status='True'),
                dict(type='ManagedClusterConditionAvailable',status='True')]))
        acm.validate_local(local)
        bad=copy.deepcopy(local)
        bad['metadata']['labels']['local-cluster']='false'
        with self.assertRaises(RuntimeError):
            acm.validate_local(bad)

    def test_foreign_pattern_not_authorized(self):
        with patch.object(guard,'optional_json',return_value={'kind':'CustomResourceDefinition'}), \
             patch.object(guard,'oc_json',side_effect=[{'items':[{
                 'metadata':{'name':'multicloud-gitops'},'spec':{'variant':'hub'}}]},
                 {'items':[]}]):
            with self.assertRaisesRegex(RuntimeError,'No unique Data Mesh'):
                guard.require_pattern()

    def test_native_region_configuration_and_local_policy(self):
        hub=(ROOT/'variants/hub/values-hub.yaml').read_text()
        region=(ROOT/'variants/hub/values-datamesh-region.yaml').read_text()
        for cfg in (hub,region):
            self.assertIn('path: charts/all/datamesh',cfg)
            self.assertIn('name: rhbk-operator',cfg)
            self.assertNotIn('chart: hashicorp-vault',cfg)
        self.assertIn('clusterGroup: datamesh-region',hub)
        self.assertIn('operator: NotIn',hub)
        policy=(ROOT/'charts/all/datamesh-acm/templates/placement.yaml').read_text()
        self.assertIn('numberOfClusters: 1',policy)
        self.assertIn('local-cluster: "true"',policy)
        self.assertIn('pruneObjectBehavior: None',policy)

    @unittest.skipUnless(shutil.which('helm'),'Helm not installed in offline test runner')
    def test_helm_render_integration(self):
        _, root=self.objects()
        values=json.dumps(root['spec']['source']['helm']['valuesObject'])
        for chart, namespace, expected in [
            ('datamesh-acm','datamesh-management',['kind: Placement','kind: Policy','datamesh-region-root']),
            ('datamesh-region',ARGO,['kind: Subscription','name: datamesh','name: openbao','name: keycloak'])]:
            output=subprocess.check_output(
                ['helm','template',chart,str(ROOT/'charts/all'/chart),'-n',namespace,'-f','-'],
                input=values,text=True)
            for token in expected:
                self.assertIn(token,output)


if __name__ == '__main__':
    unittest.main()
