#!/usr/bin/env python3

import os
import json
import getpass
import urllib.request
import urllib.parse
import urllib.error

SSO = os.environ["SSO_URL"].rstrip("/")
REALM = "data-product-hub"

USERS = {
    "mesh-admin": "/datamesh-admin",
    "mortgage-user": "/mortgage",
    "fraud-na-user": "/fraud/NA",
    "fraud-eu-user": "/fraud/EU",
    "fraud-apac-user": "/fraud/APAC",
    "unauthorized-user": None,
}

ADMIN = input("Keycloak admin username [temp-admin]: ").strip()
ADMIN = ADMIN or "temp-admin"
PASSWORD = getpass.getpass("Keycloak admin password: ")


def get_token():
    data = urllib.parse.urlencode({
        "client_id": "admin-cli",
        "grant_type": "password",
        "username": ADMIN,
        "password": PASSWORD,
    }).encode()

    req = urllib.request.Request(
        f"{SSO}/realms/master/protocol/openid-connect/token",
        data=data,
        headers={
            "Content-Type": "application/x-www-form-urlencoded"
        },
    )

    with urllib.request.urlopen(req, timeout=30) as response:
        return json.load(response)["access_token"]


TOKEN = get_token()
BASE = f"{SSO}/admin/realms/{REALM}"


def api(method, path, payload=None):
    global TOKEN

    for attempt in range(2):
        req = urllib.request.Request(
            BASE + path,
            data=json.dumps(payload).encode()
            if payload is not None else None,
            headers={
                "Authorization": f"Bearer {TOKEN}",
                "Content-Type": "application/json",
            },
            method=method,
        )

        try:
            with urllib.request.urlopen(req, timeout=30) as response:
                body = response.read()
                return json.loads(body) if body else None

        except urllib.error.HTTPError as exc:
            if exc.code == 401 and attempt == 0:
                TOKEN = get_token()
                continue
            raise RuntimeError(
                f"{method} {path}: HTTP {exc.code}"
            ) from None


def find_user(username):
    query = urllib.parse.urlencode({
        "username": username,
        "exact": "true",
    })
    users = api("GET", "/users?" + query)
    return next(
        (u for u in users if u["username"] == username),
        None,
    )


def find_group(path):
    encoded = urllib.parse.quote(path, safe="/")
    return api("GET", "/group-by-path" + encoded)


print("\n===== Validate existing realm and groups =====")

api("GET", "")

groups = {}

for path in sorted({g for g in USERS.values() if g}):
    group = find_group(path)
    groups[path] = group["id"]
    print(f"FOUND: {path}")


print("\n===== Provision validation users =====")

for username, group_path in USERS.items():

    user = find_user(username)

    if user:
        print(f"EXISTS: {username}; preserving UUID and password")
    else:
        while True:
            password = getpass.getpass(
                f"Initial password for {username}: "
            )
            confirm = getpass.getpass("Confirm password: ")

            if len(password) < 12:
                print("Use at least 12 characters.")
            elif password != confirm:
                print("Passwords do not match.")
            else:
                break

        api("POST", "/users", {
            "username": username,
            "enabled": True,
            "firstName": username,
            "lastName": "Validation",
            "credentials": [{
                "type": "password",
                "value": password,
                "temporary": True,
            }],
        })

        del password, confirm

        user = find_user(username)

        if not user:
            raise RuntimeError(f"Cannot locate created user {username}")

        print(f"CREATED: {username}")

    user_id = user["id"]

    if group_path:
        api(
            "PUT",
            f"/users/{user_id}/groups/{groups[group_path]}"
        )
        print(f"MAPPED: {username} -> {group_path}")



print("\n===== Correct extra fraud parent memberships =====")

parent_id = find_group("/fraud")["id"]

for username in ("fraud-na-user", "fraud-eu-user"):
    user = find_user(username)
    user_id = user["id"]

    memberships = api(
        "GET", f"/users/{user_id}/groups?max=1000"
    )

    paths = {g["path"] for g in memberships}

    if USERS[username] not in paths:
        raise RuntimeError(
            f"Expected regional membership missing: {username}"
        )

    if "/fraud" in paths:
        api(
            "DELETE",
            f"/users/{user_id}/groups/{parent_id}"
        )
        print(f"REMOVED: {username} -> /fraud")
    else:
        print(f"UNCHANGED: {username}")

print("\n===== Verify users and memberships =====")

valid = True

for username, expected in USERS.items():
    user = find_user(username)
    memberships = api(
        "GET", f"/users/{user['id']}/groups?max=1000"
    )

    paths = sorted(g["path"] for g in memberships)
    expected_paths = [expected] if expected else []

    passed = (
        paths == expected_paths
        and user.get("enabled", False)
    )

    valid = valid and passed

    print(
        f"{'PASS' if passed else 'FAIL'}: "
        f"{username} | {paths} | UUID={user['id']}"
    )

if not valid:
    raise SystemExit(
        "Validation failed. Review existing group memberships."
    )

print("\nAll six validation users provisioned successfully.")
