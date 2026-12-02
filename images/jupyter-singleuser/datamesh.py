"""Per-user Trino connector. Never logs or persists bearer tokens."""
import os
import time
import threading
import requests
import trino
from trino.auth import JWTAuthentication

class _Bearer(requests.auth.AuthBase):
    def __init__(self):
        self.token = None
        self.expiry = 0
        self.lock = threading.Lock()
    def __call__(self, request):
        with self.lock:
            if self.expiry <= time.time() + 60:
                url = os.environ['DATAMESH_HUB_URL'].rstrip('/') + '/hub/api/datamesh-token'
                with requests.post(url, headers={'Authorization': 'token ' + os.environ['JUPYTERHUB_API_TOKEN']}, timeout=30, allow_redirects=False) as response:
                    if response.status_code != 200:
                        raise RuntimeError(f'Data Mesh token broker HTTP {response.status_code}; sign in again or contact administrator')
                    data = response.json()
                self.token = data['access_token']
                self.expiry = data['expires_at']
            request.headers['Authorization'] = 'Bearer ' + self.token
        return request

class _Authentication(JWTAuthentication):
    def __init__(self):
        self.bearer = _Bearer()
    def set_http_session(self, session):
        session.auth = self.bearer
        return session

def connect(catalog='postgres', schema='public'):
    return trino.dbapi.connect(host=os.environ['DATAMESH_TRINO_HOST'], port=443,
        http_scheme='https', user=os.environ['JUPYTERHUB_USER'], catalog=catalog,
        schema=schema, auth=_Authentication(), verify=True, request_timeout=60)
