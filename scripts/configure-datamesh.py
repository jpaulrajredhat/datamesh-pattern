#!/usr/bin/env python3
"""Configure the already-deployed standalone Data Mesh; safe to rerun with the same recovery file."""
import argparse
from pathlib import Path
import subprocess
import sys

LIB = Path(__file__).resolve().parent / 'lib'
sys.path.insert(0, str(LIB))
from cluster_session import pinned_cluster, recovery_path, require_pattern, require_unsealed, wait_resource


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('recovery', help='The private JSON created by bootstrap-openbao.sh')
    p.add_argument('--demo-users', action='store_true', help='Create disposable demonstration users and memberships')
    p.add_argument('--ca-file', type=Path, help='Trusted ingress CA bundle; TLS verification remains enabled')
    a = p.parse_args()
    ca = a.ca_file.expanduser().resolve(strict=True) if a.ca_file else None
    with pinned_cluster() as (domain, cluster_id):
        require_pattern()
        recovery = recovery_path(a.recovery, cluster_id)
        require_unsealed()
        for crd in ('keycloaks.k8s.keycloak.org', 'externalsecrets.external-secrets.io',
                    'secretstores.external-secrets.io'):
            wait_resource(None, 'crd/' + crd)
            subprocess.run(['oc','wait','--for=condition=Established','crd/'+crd,
                            '--timeout=120s'],check=True)
        for resource in ('secretstore/openbao','externalsecret/keycloak-pgsql-user',
                         'keycloak/keycloak','deployment/keycloak-pgsql','route/keycloak'):
            wait_resource('keycloak', resource)
        subprocess.run([sys.executable, str(LIB/'bootstrap-keycloak-infrastructure.py'),
                        str(recovery), '--confirmed-domain', domain], check=True)
        for resource in ('secretstore/openbao', 'externalsecret/datamesh-iceberg-db'):
            wait_resource('datamesh', resource)
        args = [sys.executable, str(LIB/'configure-applications.py'),
                str(recovery), '--confirmed-domain', domain]
        if a.demo_users:
            args.append('--demo-users')
        if ca:
            args.extend(['--ca-file', str(ca)])
        subprocess.run(args, check=True)
        print('PASS: application configuration complete; run scripts/validate-pattern.sh.')


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, OSError, KeyError, ValueError, subprocess.CalledProcessError, EOFError) as exc:
        print('Configuration stopped: ' + (str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__), file=sys.stderr)
        sys.exit(1)
