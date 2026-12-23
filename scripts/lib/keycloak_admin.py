"""Bounded, TLS-verified Keycloak Admin API session; no credential logging."""
import argparse
import getpass
import json
import os
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request


def add_admin_args(parser):
    parser.add_argument('--admin-stdin', action='store_true',
                        help='Read admin credential JSON from stdin (installer only)')


class AdminSession:
    def __init__(self, base, context, token=None, credentials=None):
        url = urllib.parse.urlsplit(base)
        if url.scheme != 'https' or not url.hostname or url.username or url.password or url.path not in ('', '/') or url.query or url.fragment:
            raise ValueError('Keycloak URL must be an HTTPS origin')
        self.base = base.rstrip('/')
        self.context = context
        self.token = token
        self.credentials = credentials

    @classmethod
    def from_args(cls, base, context, args, *, prompt_password=False):
        credentials = None
        token = None
        if args.admin_stdin:
            credentials = json.load(sys.stdin)
        elif prompt_password:
            credentials = dict(username=input('Keycloak admin username [temp-admin]: ').strip() or 'temp-admin',
                               password=getpass.getpass('Keycloak admin password: '))
        else:
            token = os.environ.get('KC_TOKEN') or getpass.getpass('Keycloak master admin access token: ')
        return cls(base, context, token=token, credentials=credentials)

    def refresh(self):
        if not self.credentials:
            raise RuntimeError('Keycloak access token rejected or expired; obtain a fresh token and resume')
        data = urllib.parse.urlencode(dict(client_id='admin-cli', grant_type='password',
                                          **self.credentials)).encode()
        request = urllib.request.Request(self.base+'/realms/master/protocol/openid-connect/token', data=data)
        try:
            with urllib.request.urlopen(request, context=self.context, timeout=30) as response:
                self.token = json.load(response)['access_token']
        except urllib.error.HTTPError as exc:
            raise RuntimeError(f'Keycloak admin token request: HTTP {exc.code}') from None

    def request(self, method, path, payload=None, missing=False):
        if not path.startswith('/') or path.startswith('//') or urllib.parse.urlsplit(path).netloc:
            raise ValueError('Keycloak Admin API expects an origin-relative path')
        if not self.token:
            self.refresh()
        for attempt in range(2):
            request = urllib.request.Request(
                self.base+path, method=method,
                data=None if payload is None else json.dumps(payload).encode(),
                headers={'Authorization': 'Bearer '+self.token, 'Content-Type': 'application/json'})
            try:
                with urllib.request.urlopen(request, context=self.context, timeout=30) as response:
                    raw = response.read()
                    return json.loads(raw) if raw else None
            except urllib.error.HTTPError as exc:
                if exc.code == 401 and attempt == 0 and self.credentials:
                    self.refresh()
                    continue
                if missing and exc.code == 404:
                    return None
                raise RuntimeError(f'Keycloak {method} {path}: HTTP {exc.code}') from None
