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


def require_pattern():
    patterns = oc_json('get', 'pattern', '-A')['items']
    matches = [p for p in patterns if p['metadata']['name'] == 'datamesh']
    if len(matches) != 1:
        raise RuntimeError('Expected exactly one datamesh Pattern; deploy it with pattern.sh first')
    p = matches[0]
    if p['metadata'].get('deletionTimestamp') or p['spec'].get('variant') != 'standalone':
        raise RuntimeError('Only an active standalone Data Mesh Pattern is supported')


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
