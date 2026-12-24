"""Pin one OpenShift context and bind private recovery material to its cluster."""
import contextlib
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import time

REPO = Path(__file__).resolve().parents[2]


def oc_json(*args):
    return json.loads(subprocess.check_output(
        ['oc', '--request-timeout=20s', *args, '-o', 'json'], text=True))


@contextlib.contextmanager
def pinned_cluster():
    """Keep child oc calls on the selected cluster even if the active context changes."""
    context = subprocess.check_output(['oc', 'config', 'current-context'], text=True).strip()
    if not context:
        raise RuntimeError('No active OpenShift context')
    previous = os.environ.get('KUBECONFIG')
    with tempfile.TemporaryDirectory(prefix='datamesh-kubeconfig-') as d:
        path = Path(d) / 'config'
        fd = os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, 'wb') as f:
            subprocess.run(['oc', '--context', context, 'config', 'view', '--raw',
                            '--flatten', '--minify'], stdout=f, check=True)
        os.environ['KUBECONFIG'] = str(path)
        try:
            domain = oc_json('get', 'ingress.config.openshift.io', 'cluster')['spec']['domain']
            cluster_id = oc_json('get', 'clusterversion', 'version')['spec']['clusterID']
            if not domain or not cluster_id:
                raise RuntimeError('Could not identify target cluster')
            print(f'Context: {context}\nCluster domain: {domain}', flush=True)
            if input('Type cluster domain to confirm: ').strip() != domain:
                raise RuntimeError('Cancelled')
            yield domain, cluster_id
        finally:
            if previous is None:
                os.environ.pop('KUBECONFIG', None)
            else:
                os.environ['KUBECONFIG'] = previous


def wait_resource(namespace, resource, timeout=600):
    deadline = time.monotonic() + timeout
    args = ['oc', '--request-timeout=20s']
    if namespace:
        args += ['-n', namespace]
    while time.monotonic() < deadline:
        p = subprocess.run(args + ['get', resource, '--ignore-not-found', '-o', 'name'],
                           text=True, capture_output=True)
        if p.returncode == 0 and p.stdout.strip():
            return
        if p.returncode and not any(x in p.stderr.lower() for x in (
                "doesn't have a resource type", "the server could not find the requested resource",
                "notfound", "not found")):
            raise RuntimeError(f'Cannot check {namespace or "cluster"}/{resource}')
        time.sleep(5)
    raise RuntimeError(f'Timed out waiting for {namespace or "cluster"}/{resource}')


def optional_json(resource, name, namespace=None):
    args = ['oc', '--request-timeout=20s', 'get', resource, name, '--ignore-not-found', '-o', 'json']
    if namespace:
        args.extend(['-n', namespace])
    raw = subprocess.check_output(args, text=True).strip()
    return json.loads(raw) if raw else None


def require_pattern():
    """Return the verified deployment mode and Argo application identities.

    Only native active Data Mesh or the explicit ACM-local registration is
    accepted. An unrelated Pattern alone is never sufficient.
    """
    patterns = []
    if optional_json('crd', 'patterns.gitops.hybrid-cloud-patterns.io'):
        patterns = oc_json('get', 'pattern', '-A')['items']
    matches = [p for p in patterns if p['metadata']['name'] == 'datamesh']
    base = ['datamesh', 'datamesh-secrets', 'keycloak', 'keycloak-credentials',
            'keycloak-secrets', 'openbao']
    if matches:
        if len(matches) != 1 or len(patterns) != 1:
            raise RuntimeError('Unexpected overlapping Patterns; verify ownership')
        p = matches[0]
        variant = p['spec'].get('variant')
        if p['metadata'].get('deletionTimestamp') or variant not in ('standalone', 'hub'):
            raise RuntimeError('Only an active native Data Mesh standalone or hub Pattern is supported')
        apps = ['datamesh-'+variant, *base, 'openshift-external-secrets']
        if variant == 'hub':
            apps.append('acm')
        return {'mode': variant, 'namespace': 'vp-gitops', 'apps': apps}

    apps = oc_json('get', 'applications.argoproj.io', '-A')['items']
    roots = [a for a in apps if a['metadata']['name'] == 'datamesh-acm']
    if len(roots) != 1:
        raise RuntimeError('No unique Data Mesh native Pattern or ACM-local GitOps root; verify deployment')
    root = roots[0]
    ns = root['metadata']['namespace']
    cluster_id = oc_json('get', 'clusterversion', 'version')['spec']['clusterID']
    def owned(app, path):
        m, spec = app['metadata'], app['spec']
        ann = m.get('annotations', {})
        return (m['namespace'] == ns and not m.get('deletionTimestamp') and
                ann.get('datamesh.io/installation-mode') == 'acm-local' and
                ann.get('datamesh.io/cluster-id') == cluster_id and
                spec.get('project') == 'datamesh-integration' and
                spec.get('source', {}).get('path') == path and
                spec.get('destination', {}).get('server') == 'https://kubernetes.default.svc')
    if not owned(root, 'charts/all/datamesh-acm'):
        raise RuntimeError('ACM root has invalid ownership or cluster binding')
    region = [a for a in apps if a['metadata']['name'] == 'datamesh-region-root' and
              owned(a, 'charts/all/datamesh-region')]
    if len(region) != 1:
        raise RuntimeError('Wait for the ACM policy to create the regional GitOps root')
    source = root['spec']['source']
    region_source = region[0]['spec']['source']
    if any(region_source.get(k) != source.get(k) for k in ('repoURL','targetRevision')):
        raise RuntimeError('ACM root and regional application repository mismatch')
    children = {
        'openbao': ('openbao','openbao'),
        'datamesh-secrets': ('openbao-config','datamesh'),
        'keycloak-secrets': ('openbao-config','keycloak'),
        'keycloak-credentials': ('keycloak-credentials','keycloak'),
        'keycloak': ('keycloak','keycloak'),
        'datamesh': ('datamesh','datamesh'),
    }
    for name, (path, dest) in children.items():
        candidates = [a for a in apps if a['metadata']['name'] == name]
        if len(candidates) != 1:
            raise RuntimeError('Wait for unique ACM Data Mesh application: '+name)
        a = candidates[0]
        if (not owned(a, 'charts/all/'+path) or
                a['spec']['destination'].get('namespace') != dest or
                any(a['spec']['source'].get(k) != source.get(k) for k in ('repoURL','targetRevision'))):
            raise RuntimeError('Unverified ACM application: '+name)
    decisions = oc_json('get', 'placementdecisions', '-n', 'datamesh-management',
                        '-l', 'cluster.open-cluster-management.io/placement=datamesh-local')['items']
    names = {d['clusterName'] for p in decisions for d in p.get('status', {}).get('decisions', [])}
    if names != {'local-cluster'}:
        raise RuntimeError('ACM placement must select only local-cluster')
    for n in ('openbao','keycloak','datamesh'):
        m = oc_json('get', 'namespace', n)['metadata']
        if (m.get('annotations', {}).get('datamesh.io/cluster-id') != cluster_id or
                m.get('annotations', {}).get('datamesh.io/installation-mode') != 'acm-local'):
            raise RuntimeError('Unverified ACM Data Mesh namespace: '+n)
    return {'mode': 'acm-local', 'namespace': ns,
            'apps': ['datamesh-acm','datamesh-region-root',*base]}


def private_file(path):
    st = path.lstat()
    if not stat.S_ISREG(st.st_mode) or st.st_mode & 0o077 or st.st_uid != os.getuid():
        raise RuntimeError(f'Expected a private regular file owned by this user: {path}')


def recovery_path(raw, cluster_id, *, create_binding=False, repo=REPO):
    """Refuse unbound/foreign/unsafe recovery material; never overwrite any file."""
    p = Path(raw).expanduser()
    if not p.is_absolute() or p.is_symlink():
        raise RuntimeError('Use an absolute recovery file path outside Git, without a symlink')
    parent = p.parent.resolve(strict=True)
    st = parent.stat()
    if not parent.is_dir() or st.st_mode & 0o077 or st.st_uid != os.getuid():
        raise RuntimeError('Recovery directory must be private (0700) and owned by this user')
    p = parent / p.name
    repo = Path(repo).resolve()
    if p == repo or repo in p.parents:
        raise RuntimeError('Recovery material must be outside the Git repository')
    binding = p.with_name(p.name + '.cluster-id')
    if binding.exists() or binding.is_symlink():
        private_file(binding)
        if binding.read_text().strip() != cluster_id:
            raise RuntimeError('Recovery file belongs to another OpenShift cluster')
    elif p.exists() or not create_binding:
        raise RuntimeError('Recovery path has no installer cluster binding; do not adopt old credentials')
    else:
        fd = os.open(binding, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, 'w') as f:
            f.write(cluster_id + '\n')
    if p.exists() or p.is_symlink():
        private_file(p)
        try:
            data = json.loads(p.read_text())
            keys = data['unseal_keys_b64']
            token = data['root_token']
            if (not isinstance(keys, list) or len(keys) != 3
                    or any(not isinstance(k, str) or not k for k in keys)
                    or not isinstance(token, str) or not token):
                raise ValueError()
        except (ValueError, TypeError, KeyError):
            raise RuntimeError('Recovery JSON incomplete; preserve it and investigate, never reinitialize') from None
    elif not create_binding:
        raise RuntimeError('Recovery file does not exist; run bootstrap-openbao.sh first')
    return p


def require_unsealed():
    r = subprocess.run(['oc', '-n', 'openbao', 'exec', 'openbao-0', '--',
                        'bao', 'status', '-format=json'], capture_output=True, text=True)
    if r.returncode not in (0, 2):
        raise RuntimeError('OpenBao is unreachable; run bootstrap-openbao.sh')
    state = json.loads(r.stdout)
    if state.get('initialized') is not True or state.get('sealed') is not False:
        raise RuntimeError('OpenBao not initialized/unsealed; run bootstrap-openbao.sh')
