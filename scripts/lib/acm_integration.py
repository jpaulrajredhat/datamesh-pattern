"""Register a Data Mesh root application on an existing ACM/GitOps hub.

No Pattern, operator subscription, workload object or existing application is
installed/changed here. ACM and Argo reconcile the published Helm charts.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import urlsplit

from cluster_session import oc_json, pinned_cluster

ROOT = Path(__file__).resolve().parents[2]
ROOT_APP = 'datamesh-acm'
REGION_APP = 'datamesh-region-root'
PROJECT = 'datamesh-integration'
MGMT = 'datamesh-management'
APP_NAMES = {ROOT_APP, REGION_APP, 'openbao', 'datamesh-secrets',
             'keycloak-secrets', 'keycloak-credentials', 'keycloak', 'datamesh'}
WORKLOAD_NS = ('datamesh', 'keycloak', 'openbao', MGMT)
SERVER = 'https://kubernetes.default.svc'


def run(*args, data=None):
    return subprocess.check_output(args, input=data, text=True, cwd=ROOT).strip()


def optional(resource, name, namespace=None):
    args = ['oc', '--request-timeout=20s', 'get', resource, name]
    if namespace:
        args += ['-n', namespace]
    raw = run(*args, '--ignore-not-found', '-o', 'json')
    return json.loads(raw) if raw else None


def condition(obj, name):
    return any(c.get('type') == name and c.get('status') == 'True'
               for c in obj.get('status', {}).get('conditions', []))


def supported_ocp(version):
    # Evaluated GitOps 1.22 OCP range; newer major releases require validation.
    m = re.match(r'^4\.(\d+)\.', version or '')
    return bool(m and 18 <= int(m.group(1)) <= 22)


def published_source():
    if run('git', 'status', '--porcelain', '--untracked-files=no'):
        raise RuntimeError('Commit tracked changes before deploying')
    remote = os.environ.get('TARGET_ORIGIN', 'gitops')
    url = run('git', 'remote', 'get-url', remote)
    u = urlsplit(url)
    if u.scheme != 'https' or not u.hostname or u.username or u.password or u.query or u.fragment or not u.path.strip('/'):
        raise RuntimeError('Use a credential-free HTTPS Git remote')
    branch = run('git', 'symbolic-ref', '--short', 'HEAD')
    if os.environ.get('TARGET_BRANCH', branch) != branch:
        raise RuntimeError('TARGET_BRANCH must be the checked-out published branch')
    head = run('git', 'rev-parse', 'HEAD')
    remote_ref = run('git', 'ls-remote', remote, 'refs/heads/' + branch)
    if remote_ref.split() != [head, 'refs/heads/' + branch]:
        raise RuntimeError('Push the current branch before registering GitOps')
    return url, branch


def discover_argo(instances):
    requested = os.environ.get('VP_DATAMESH_ARGO_NAMESPACE')
    hits = [a for a in instances if not requested or a['metadata']['namespace'] == requested]
    if len(hits) != 1:
        raise RuntimeError('Expected one ArgoCD instance; choose VP_DATAMESH_ARGO_NAMESPACE if ambiguous')
    a = hits[0]
    if a['metadata'].get('deletionTimestamp'):
        raise RuntimeError('Selected ArgoCD instance is terminating')
    if a.get('status', {}).get('phase') not in ('Available', 'Running'):
        raise RuntimeError('Selected ArgoCD instance is not Available')
    return a['metadata']['namespace']


def validate_local(cluster):
    if (cluster.get('metadata', {}).get('name') != 'local-cluster'
            or cluster['metadata'].get('labels', {}).get('local-cluster') != 'true'
            or not cluster.get('spec', {}).get('hubAcceptsClient')
            or not condition(cluster, 'ManagedClusterJoined')
            or not condition(cluster, 'ManagedClusterConditionAvailable')):
        raise RuntimeError('ACM local-cluster is not accepted, joined and available')
    if cluster['metadata'].get('labels', {}).get('cluster.open-cluster-management.io/clusterset') != 'default':
        raise RuntimeError('This local integration requires local-cluster in the default cluster set')
    if cluster['metadata'].get('labels', {}).get('name') != 'local-cluster':
        raise RuntimeError('Expected the standard ACM local-cluster name label')


def desired_objects(repo, revision, domain, cluster_id, argo):
    integration = dict(repoURL=repo, revision=revision, domain=domain, clusterID=cluster_id,
                       argoNamespace=argo, clusterSet='default')
    ann = {'datamesh.io/installation-mode': 'acm-local', 'datamesh.io/cluster-id': cluster_id}
    def meta(name):
        return dict(name=name, namespace=argo, annotations=dict(ann),
                    labels={'app.kubernetes.io/part-of': 'datamesh'})
    project = dict(apiVersion='argoproj.io/v1alpha1', kind='AppProject', metadata=meta(PROJECT),
                   spec=dict(description='Data Mesh local ACM integration (admin-approved repository)',
                             sourceRepos=[repo],
                             destinations=[dict(server=SERVER, namespace=n)
                                           for n in sorted(set(WORKLOAD_NS + (argo,)))],
                             clusterResourceWhitelist=[
                                 dict(group='', kind='Namespace'),
                                 dict(group='rbac.authorization.k8s.io', kind='ClusterRoleBinding')]))
    root = dict(apiVersion='argoproj.io/v1alpha1', kind='Application', metadata=meta(ROOT_APP),
                spec=dict(project=PROJECT,
                          source=dict(repoURL=repo, targetRevision=revision, path='charts/all/datamesh-acm',
                                      helm=dict(valuesObject=dict(integration=integration))),
                          destination=dict(server=SERVER, namespace=MGMT),
                          syncPolicy=dict(automated=dict(prune=False, selfHeal=True),
                                          retry=dict(limit=20), syncOptions=['CreateNamespace=true'])))
    return project, root


def contains(actual, expected):
    """Allow API-added defaults, never missing or changed requested fields."""
    if isinstance(expected, dict):
        return isinstance(actual, dict) and all(k in actual and contains(actual[k], v)
                                               for k, v in expected.items())
    if isinstance(expected, list):
        return actual == expected
    return actual == expected


def assert_owned(actual, desired):
    if actual is None:
        return
    m, d = actual['metadata'], desired['metadata']
    if (m.get('deletionTimestamp') or m.get('ownerReferences') or
            m.get('annotations', {}).get('argocd.argoproj.io/tracking-id') or
            not contains(m.get('annotations', {}), d['annotations']) or
            not contains(actual.get('spec', {}), desired['spec'])):
        raise RuntimeError('Refusing to adopt or modify existing ' + desired['kind'] + '/' + d['name'])


def check_crd(name, version):
    crd = oc_json('get', 'crd', name)
    if not condition(crd, 'Established') or not any(v['name'] == version and v.get('served')
                                                    for v in crd['spec']['versions']):
        raise RuntimeError(f'CRD {name} does not serve {version}')


def validate_existing_hub():
    for name, version in [
        ('managedclusters.cluster.open-cluster-management.io', 'v1'),
        ('managedclustersetbindings.cluster.open-cluster-management.io', 'v1beta2'),
        ('placements.cluster.open-cluster-management.io', 'v1beta1'),
        ('placementdecisions.cluster.open-cluster-management.io', 'v1beta1'),
        ('policies.policy.open-cluster-management.io', 'v1'),
        ('placementbindings.policy.open-cluster-management.io', 'v1'),
        ('externalsecrets.external-secrets.io', 'v1'),
        ('secretstores.external-secrets.io', 'v1'),
        ('applications.argoproj.io', 'v1alpha1'),
        ('appprojects.argoproj.io', 'v1alpha1')]:
        check_crd(name, version)
    hubs = oc_json('get', 'multiclusterhubs.operator.open-cluster-management.io', '-A')['items']
    if len(hubs) != 1 or hubs[0].get('status', {}).get('phase') != 'Running':
        raise RuntimeError('One running ACM MultiClusterHub is required')
    local = oc_json('get', 'managedcluster', 'local-cluster')
    validate_local(local)
    oc_json('get', 'managedclusterset', 'default')
    if local['metadata'].get('labels', {}).get(
            'feature.open-cluster-management.io/addon-config-policy-controller') != 'available':
        raise RuntimeError('ACM local-cluster configuration policy controller must be available')
    csvs = oc_json('get', 'csv', '-A')['items']
    gitops = [c for c in csvs if c['metadata']['name'].startswith('openshift-gitops-operator.')
              and c.get('status', {}).get('phase') == 'Succeeded']
    if gitops and not any(c.get('spec', {}).get('version', '').startswith('1.22.') for c in gitops):
        raise RuntimeError('R15 requires OpenShift GitOps 1.22 for the existing-hub integration')
    if not gitops:
        print('NOTE: GitOps version is not exposed by a Succeeded CSV; verify GitOps 1.22 separately.')
    # Do not assume an arbitrary ESO installation is compatible with R14's scoped RBAC.
    oc_json('get', 'serviceaccount', 'external-secrets', '-n', 'external-secrets')
    d = oc_json('get', 'deployment', 'external-secrets', '-n', 'external-secrets')
    if not condition(d, 'Available') or not d.get('status', {}).get('availableReplicas', 0):
        raise RuntimeError('Existing external-secrets controller is not ready')
    return discover_argo(oc_json('get', 'argocd', '-A')['items'])


def check_capacity_and_version():
    version = oc_json('get', 'clusterversion', 'version')['status']['desired']['version']
    if not supported_ocp(version):
        raise RuntimeError(f'OpenShift {version}: R15 accepts 4.18–4.22 for GitOps 1.22')
    nodes = oc_json('get', 'nodes')['items']
    if not nodes or any(not condition(n, 'Ready') or
                        not any(c.get('type') == 'DiskPressure' and c.get('status') == 'False'
                                for c in n.get('status', {}).get('conditions', [])) for n in nodes):
        raise RuntimeError('Nodes must be Ready and free from DiskPressure')
    sc = oc_json('get', 'storageclass')['items']
    defaults = [s for s in sc if s['metadata'].get('annotations', {}).get(
        'storageclass.kubernetes.io/is-default-class') == 'true']
    if len(defaults) != 1:
        raise RuntimeError('Exactly one default StorageClass is required')


def check_fresh(argo):
    existing = [n for n in WORKLOAD_NS if optional('namespace', n)]
    if existing:
        raise RuntimeError('Existing namespaces: ' + ', '.join(existing) + '; refusing adoption')
    apps = oc_json('get', 'applications.argoproj.io', '-A')['items']
    clashes = [a['metadata']['namespace']+'/'+a['metadata']['name'] for a in apps
               if a['metadata']['name'] in APP_NAMES]
    if clashes:
        raise RuntimeError('Existing application names: ' + ', '.join(clashes))
    if optional('crd', 'patterns.gitops.hybrid-cloud-patterns.io'):
        patterns = oc_json('get', 'pattern', '-A')['items']
        if any(p['metadata']['name'] == 'datamesh' for p in patterns):
            raise RuntimeError('A native Data Mesh Pattern already exists; do not mix deployment modes')
    # An existing RHBK install may conflict with namespace-scoped operator installation.
    csvs = oc_json('get', 'csv', '-A')['items']
    if any(c['metadata']['name'].startswith(('rhbk-operator.', 'keycloak-operator.'))
           for c in csvs):
        raise RuntimeError('An existing Keycloak operator requires explicit ownership review')
    if optional('clusterrolebinding', 'openbao-openbao-token-review'):
        raise RuntimeError('Existing OpenBao ClusterRoleBinding requires ownership review')


def validate_render(root):
    values = json.dumps(root['spec']['source']['helm']['valuesObject'])
    # JSON is valid YAML; stdin avoids shell interpolation of any input.
    for chart, ns in [('datamesh-acm', MGMT), ('datamesh-region', root['metadata']['namespace'])]:
        run('helm', 'template', chart, 'charts/all/'+chart, '-n', ns, '-f', '-', data=values)
    domain = root['spec']['source']['helm']['valuesObject']['integration']['domain']
    for chart, ns in [('datamesh', 'datamesh'), ('keycloak', 'keycloak')]:
        run('helm', 'lint', 'charts/all/'+chart, '--namespace', ns,
            '-f', 'values-global.yaml', '-f', 'variants/standalone/values-standalone.yaml',
            '--set-string', 'global.localClusterDomain='+domain)


def register(domain, cluster_id, *, check_only=False):
    check_capacity_and_version()
    argo = validate_existing_hub()
    repo, branch = published_source()
    project, root = desired_objects(repo, branch, domain, cluster_id, argo)
    p = optional('appproject.argoproj.io', PROJECT, argo)
    a = optional('application.argoproj.io', ROOT_APP, argo)
    assert_owned(p, project)
    assert_owned(a, root)
    if a:
        if not p:
            raise RuntimeError('Integration root exists without its project; investigate')
        print(f'Existing owned root {argo}/{ROOT_APP}; no changes.')
        return
    check_fresh(argo)
    validate_render(root)
    if check_only:
        print(f'PASS: existing ACM/GitOps integration preflight ({argo}); no changes.')
        return
    # Create only. Never apply an update to an unrelated resource and never delete.
    # A project left by a failed root create is safe to retry if it remains identical.
    for actual, item in ((p, project), (a, root)):
        if actual is not None:
            continue
        body = json.dumps(item)
        run('oc', 'create', '--dry-run=server', '-f', '-', data=body)
        print(run('oc', 'create', '-f', '-', data=body), flush=True)
    print(f'Registered {argo}/{ROOT_APP}. ACM placement and Argo will reconcile the charts.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='Read-only checks; do not register')
    args = parser.parse_args()
    if args.check:
        domain = oc_json('get', 'ingress.config.openshift.io', 'cluster')['spec']['domain']
        cluster_id = oc_json('get', 'clusterversion', 'version')['spec']['clusterID']
        register(domain, cluster_id, check_only=True)
    else:
        with pinned_cluster() as (domain, cluster_id):
            register(domain, cluster_id)


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, subprocess.CalledProcessError, KeyError, ValueError) as exc:
        print(f'ERROR: {exc}', file=sys.stderr)
        sys.exit(1)
