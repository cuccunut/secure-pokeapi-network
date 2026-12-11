#!/usr/bin/env python3
"""Minimal client of the API written with `requests`, as an external client
of lab 3 would be: the only change for lab 4 is the HTTPS URL and trusting the
internal CA (verify=...).

    usage: requests-client.py <base url> <ca certificate> <username> <password>
"""
import sys

import requests

base, ca_cert, username, password = sys.argv[1:5]
session = requests.Session()
session.verify = ca_cert

assert session.get(f"{base}/version").json() == {"service": "secure-pokeapi", "version": "1.0.0"}

token = session.post(f"{base}/login", json={"username": username, "password": password}).json()["token"]
session.headers["Authorization"] = f"Bearer {token}"

doc = {"dex": 7, "name": "Squirtle", "types": ["water"],
       "attacks": [{"name": "Water Gun", "type": "water", "level": 7}]}
url = f"{base}/user/{username}/pokedex/7"

assert session.put(url, json=doc).status_code == 201
assert session.get(url).json() == doc
assert session.get(f"{base}/user/{username}/pokedex").json() == [{"dex": 7, "name": "Squirtle"}]
assert session.delete(url).status_code == 204
assert session.get(url).status_code == 404

print("version, login, PUT, GET, list and DELETE work")
