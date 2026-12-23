"""Initialize and unseal OpenBao after native Validated Patterns deployment."""
import argparse
from pathlib import Path
import subprocess
import sys

from cluster_session import pinned_cluster, recovery_path, require_pattern, require_unsealed, wait_resource

LIB = Path(__file__).resolve().parent


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('recovery', help='Absolute private recovery JSON path (outside Git)')
    a = p.parse_args()
    with pinned_cluster() as (_, cluster_id):
        require_pattern()
        recovery = recovery_path(a.recovery, cluster_id, create_binding=True)
        wait_resource('openbao', 'pod/openbao-0')
        command = ['bash', str(LIB / 'openbao-bootstrap.sh'), str(recovery)]
        rc = subprocess.run(command).returncode
        if rc == 2:
            print('Use two distinct unseal shares interactively. Keep recovery material private.', flush=True)
            for _ in range(3):
                subprocess.run(['oc','-n','openbao','exec','-it','openbao-0','--',
                                'bao','operator','unseal'], check=True)
                rc = subprocess.run(command).returncode
                if rc != 2:
                    break
        if rc:
            raise RuntimeError('OpenBao bootstrap incomplete; preserve recovery file and resolve the error')
        recovery_path(recovery, cluster_id)
        require_unsealed()
        subprocess.run(['bash', str(LIB / 'openbao-configure.sh'), str(recovery)], check=True)
        print('PASS: OpenBao initialized, unsealed and Kubernetes authentication configured.')
        print('Next: python3 scripts/configure-datamesh.py <same recovery JSON>')


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, OSError, KeyError, ValueError, subprocess.CalledProcessError, EOFError) as exc:
        print('Bootstrap stopped: ' + (str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__), file=sys.stderr)
        sys.exit(1)
