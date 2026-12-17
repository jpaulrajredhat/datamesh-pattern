#!/usr/bin/env python3

import os
import argparse
import ssl
import sys
from keycloak_admin import AdminSession, add_admin_args
import json
import getpass
import urllib.request
import urllib.parse
import urllib.error

parser = argparse.ArgumentParser(description="Provision disposable demonstration users only")
parser.add_argument('--ca-file')
add_admin_args(parser)
args = parser.parse_args()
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

session = AdminSession.from_args(SSO, ssl.create_default_context(cafile=args.ca_file),
                                 args, prompt_password=True)
if args.admin_stdin:
    # The parent supplied admin JSON on stdin; restore a terminal for demo prompts.
    sys.stdin = open('/dev/tty')
BASE = f"/admin/realms/{REALM}"

def api(method, path, payload=None):
    return session.request(method, BASE + path, payload)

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
            "email": username + "@example.invalid",
            "emailVerified": True,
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

for username in ("fraud-na-user", "fraud-eu-user", "fraud-apac-user"):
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
