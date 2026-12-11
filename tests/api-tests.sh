#!/usr/bin/env bash
# -----------------------------------------------------------------------------
# End-to-end tests of the API, through the router and pokeapi-broker.
#
# Tests 1-12 are the acceptance tests of lab 3 (same requests, same expected
# answers); only the base URL (now HTTPS) and the user names change. The names
# carry a per-run suffix, so the suite can be run again without restarting the
# system. Tests 13-16 cover what lab 4 adds (HTTPS, internal endpoints).
#
#   API_URL  base URL of the API   (default https://localhost:5000)
#   CA_CERT  internal CA           (default secrets/pki/ca.crt)
# -----------------------------------------------------------------------------
cd "$(dirname "$0")/.."
source tests/lib.sh

BASE="${API_URL:-https://localhost:5000}"
CA_CERT="${CA_CERT:-secrets/pki/ca.crt}"
H="Content-Type: application/json"

# Every request trusts the internal CA, exactly as a client of the system must.
curl() { command curl --cacert "$CA_CERT" --max-time 20 "$@"; }

RUN_ID=$(printf '%06d' $(( ($(date +%s) * 7 + RANDOM) % 1000000 )))
ASH="ash_$RUN_ID"
MISTY="misty_$RUN_ID"
LOCKOUT="lockout_$RUN_ID"

if ! curl -s -o /dev/null "$BASE/version"; then
    echo "ERROR: the API is not reachable on $BASE (did you run 'make run'?)"
    exit 1
fi

echo "=========================================================="
echo "   Secure PokeAPI - API end-to-end tests ($BASE)"
echo "   test users: $ASH, $MISTY"
echo "=========================================================="

# ------------------------------------------------------------------------------
section "Test 1: GET /version without token"
CODE=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/version")
check "GET /version returns 200" "200" "$CODE"
VERSION_BODY=$(curl -s "$BASE/version")
check "body is {\"service\": \"secure-pokeapi\", \"version\": \"1.0.0\"}" \
    '{"service": "secure-pokeapi", "version": "1.0.0"}' \
    "$(echo "$VERSION_BODY" | python3 -c 'import sys, json; print(json.dumps(json.load(sys.stdin), sort_keys=True))')"

# ------------------------------------------------------------------------------
section "Test 2: POST /signup creates ash and misty"
RES=$(curl -s -w "\n%{http_code}" -X POST "$BASE/signup" -H "$H" -d "{\"username\":\"$ASH\",\"password\":\"pikachu_password_123\"}")
BODY_ASH=$(echo "$RES" | head -n 1)
check "POST /signup $ASH returns 201" "201" "$(echo "$RES" | tail -n 1)"
SAFE=$(echo "$BODY_ASH" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print('OK' if d == {'username': '$ASH'} else 'LEAK')")
check "signup response contains only the username (no token, password or hash)" "OK" "$SAFE"

CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/signup" -H "$H" -d "{\"username\":\"$MISTY\",\"password\":\"staryu_water_pwd_456\"}")
check "POST /signup $MISTY returns 201" "201" "$CODE"

# ------------------------------------------------------------------------------
section "Test 3: POST /signup with an existing user"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/signup" -H "$H" -d "{\"username\":\"$ASH\",\"password\":\"another_password\"}")
check "duplicate signup returns 409" "409" "$CODE"

# ------------------------------------------------------------------------------
section "Test 4: POST /signup with invalid usernames and malformed bodies"
for INVALID_USER in "../x" "Ash" "a" "user_with_more_than_twenty_characters" "has space" "user@name" "user#1"; do
    CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/signup" -H "$H" -d "{\"username\":\"$INVALID_USER\",\"password\":\"validpass123\"}")
    check "invalid username '$INVALID_USER' returns 422" "422" "$CODE"
done
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/signup" -H "$H" -d 'not valid json')
check "malformed JSON returns 400" "400" "$CODE"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/signup" -H "$H" -d '{"username":"valid_brock"}')
check "missing password returns 400" "400" "$CODE"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/signup" -H "$H" -d '{"password":"somepassword"}')
check "missing username returns 400" "400" "$CODE"

# ------------------------------------------------------------------------------
section "Test 5: POST /login with valid and invalid credentials"
LOGIN_RES=$(curl -s -X POST "$BASE/login" -H "$H" -d "{\"username\":\"$ASH\",\"password\":\"pikachu_password_123\"}")
ASH_TOKEN=$(echo "$LOGIN_RES" | python3 -c "import sys, json; print(json.load(sys.stdin).get('token', ''))" 2>/dev/null)
if [ -n "$ASH_TOKEN" ]; then pass "valid login returns a token (${ASH_TOKEN:0:12}...)"; else fail "valid login: no token in $LOGIN_RES"; fi

RES=$(curl -s -w "\n%{http_code}" -X POST "$BASE/login" -H "$H" -d "{\"username\":\"$ASH\",\"password\":\"wrong_password\"}")
BODY_WRONG_PW=$(echo "$RES" | head -n 1)
check "wrong password returns 401" "401" "$(echo "$RES" | tail -n 1)"
RES=$(curl -s -w "\n%{http_code}" -X POST "$BASE/login" -H "$H" -d '{"username":"nonexistent_user","password":"any_password"}')
BODY_NO_USER=$(echo "$RES" | head -n 1)
check "nonexistent user returns 401" "401" "$(echo "$RES" | tail -n 1)"
check "same error message for wrong password and nonexistent user" "$BODY_WRONG_PW" "$BODY_NO_USER"

# ------------------------------------------------------------------------------
section "Test 6: authenticated endpoints without a valid token"
CODE=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/user/$ASH/pokedex")
check "no Authorization header returns 401" "401" "$CODE"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer invalid_garbage_token_value" "$BASE/user/$ASH/pokedex")
check "garbage token returns 401" "401" "$CODE"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $(printf '%064d' 0)" "$BASE/user/$ASH/pokedex")
check "well-formed but unknown token returns 401" "401" "$CODE"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Basic dXNlcjpwYXNz" "$BASE/user/$ASH/pokedex")
check "non-Bearer scheme returns 401" "401" "$CODE"

# ------------------------------------------------------------------------------
section "Test 7: CRUD with ash's token"
PIKACHU_DOC='{
  "dex": 25,
  "name": "Pikachu",
  "types": ["electric"],
  "attacks": [
    {"name": "Thunder Shock", "type": "electric", "level": 1},
    {"name": "Thunder Wave", "type": "electric", "level": 10}
  ]
}'
AUTH="Authorization: Bearer $ASH_TOKEN"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE/user/$ASH/pokedex/25" -H "$H" -H "$AUTH" -d "$PIKACHU_DOC")
check "first PUT /user/$ASH/pokedex/25 returns 201" "201" "$CODE"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE/user/$ASH/pokedex/25" -H "$H" -H "$AUTH" -d "$PIKACHU_DOC")
check "second identical PUT returns 200" "200" "$CODE"

RES=$(curl -s -w "\n%{http_code}" -H "$AUTH" "$BASE/user/$ASH/pokedex/25")
check "GET /user/$ASH/pokedex/25 returns 200" "200" "$(echo "$RES" | tail -n 1)"
SAME=$(echo "$RES" | sed '$d' | python3 -c "
import sys, json
print('YES' if json.load(sys.stdin) == json.loads('''$PIKACHU_DOC''') else 'NO')")
check "GET returns the stored document" "YES" "$SAME"

LIST_BODY=$(curl -s -H "$AUTH" "$BASE/user/$ASH/pokedex")
check "GET /user/$ASH/pokedex lists the summary [{dex: 25, name: Pikachu}]" '[{"dex": 25, "name": "Pikachu"}]' \
    "$(echo "$LIST_BODY" | python3 -c 'import sys, json; print(json.dumps(json.load(sys.stdin)))')"

# ------------------------------------------------------------------------------
section "Test 8: cross-access (ash's token on misty's Pokedex -> 403)"
for OP in "GET /user/$MISTY/pokedex" "GET /user/$MISTY/pokedex/25" "PUT /user/$MISTY/pokedex/25" "DELETE /user/$MISTY/pokedex/25"; do
    METHOD=${OP%% *}
    URI=${OP#* }
    if [ "$METHOD" = "PUT" ]; then
        CODE=$(curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE$URI" -H "$H" -H "$AUTH" -d "$PIKACHU_DOC")
    else
        CODE=$(curl -s -o /dev/null -w "%{http_code}" -X "$METHOD" "$BASE$URI" -H "$AUTH")
    fi
    check "cross-access $METHOD $URI returns 403" "403" "$CODE"
done

# ------------------------------------------------------------------------------
section "Test 9: validation and cross-field rules"
put_code() { curl -s -o /dev/null -w "%{http_code}" -X PUT "$BASE/user/$ASH/pokedex/$1" -H "$H" -H "$AUTH" -d "$2"; }
check "repeated types returns 422" "422" \
    "$(put_code 25 '{"dex":25,"name":"Pikachu","types":["electric","electric"],"attacks":[{"name":"T Shock","type":"electric","level":1}]}')"
check "duplicate attack names returns 422" "422" \
    "$(put_code 25 '{"dex":25,"name":"Pikachu","types":["electric"],"attacks":[{"name":"Thunder","type":"electric","level":1},{"name":"Thunder","type":"electric","level":5}]}')"
check "extra field returns 400" "400" \
    "$(put_code 25 '{"dex":25,"name":"Pikachu","types":["electric"],"attacks":[{"name":"T Shock","type":"electric","level":1}],"extra":"forbidden"}')"
check "body dex different from the URL dex returns 422" "422" \
    "$(put_code 25 '{"dex":1,"name":"Bulbasaur","types":["grass"],"attacks":[{"name":"Tackle","type":"normal","level":1}]}')"
check "unknown type returns 422" "422" \
    "$(put_code 25 '{"dex":25,"name":"Pikachu","types":["plasma"],"attacks":[{"name":"T Shock","type":"electric","level":1}]}')"
check "attack level out of range returns 422" "422" \
    "$(put_code 25 '{"dex":25,"name":"Pikachu","types":["electric"],"attacks":[{"name":"T Shock","type":"electric","level":101}]}')"
check "dex in the URL out of range returns 422" "422" \
    "$(put_code 2000 '{"dex":2000,"name":"Pikachu","types":["electric"],"attacks":[{"name":"T Shock","type":"electric","level":1}]}')"
BIG_PAYLOAD=$(python3 -c "
import json
print(json.dumps({'dex': 25, 'name': 'Pikachu', 'types': ['electric'],
                  'attacks': [{'name': 'T Shock', 'type': 'electric', 'level': 1}], 'pad': 'X' * 15000}))")
check "body larger than 10 KB returns 400" "400" "$(put_code 25 "$BIG_PAYLOAD")"

# ------------------------------------------------------------------------------
section "Test 10: hostile input and path traversal"
RES=$(curl -s -w "\n%{http_code}" -H "$AUTH" "$BASE/user/..%2F..%2Fetc/pokedex/25")
check "GET /user/..%2F..%2Fetc/pokedex/25 returns 403" "403" "$(echo "$RES" | tail -n 1)"
if echo "$RES" | grep -q "root:"; then fail "path traversal leaked system content"; else pass "no system content in the answer"; fi
check "GET /user/$ASH/pokedex/abc returns 400" "400" "$(curl -s -o /dev/null -w "%{http_code}" -H "$AUTH" "$BASE/user/$ASH/pokedex/abc")"
check "GET /user/$ASH/pokedex/025 returns 400" "400" "$(curl -s -o /dev/null -w "%{http_code}" -H "$AUTH" "$BASE/user/$ASH/pokedex/025")"
ERROR_BODY=$(curl -s -H "$AUTH" "$BASE/user/$ASH/pokedex/abc")
if echo "$ERROR_BODY" | grep -qiE "traceback|/opt/|/var/lib|gunicorn|werkzeug"; then
    fail "error answers leak implementation details: $ERROR_BODY"
else
    pass "error answers are short JSON without internal details"
fi

# ------------------------------------------------------------------------------
section "Test 11: login rate limiting"
for i in 1 2 3 4 5; do
    curl -s -o /dev/null -X POST "$BASE/login" -H "$H" -d "{\"username\":\"$LOCKOUT\",\"password\":\"incorrect_pwd\"}"
done
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/login" -H "$H" -d "{\"username\":\"$LOCKOUT\",\"password\":\"incorrect_pwd\"}")
check "6th consecutive failed login returns 429" "429" "$CODE"

# ------------------------------------------------------------------------------
section "Test 12: DELETE /user/ash/pokedex/25"
check "DELETE an existing entry returns 204" "204" "$(curl -s -o /dev/null -w "%{http_code}" -X DELETE -H "$AUTH" "$BASE/user/$ASH/pokedex/25")"
check "DELETE it again returns 404" "404" "$(curl -s -o /dev/null -w "%{http_code}" -X DELETE -H "$AUTH" "$BASE/user/$ASH/pokedex/25")"
check "GET the deleted entry returns 404" "404" "$(curl -s -o /dev/null -w "%{http_code}" -H "$AUTH" "$BASE/user/$ASH/pokedex/25")"

# ------------------------------------------------------------------------------
section "Test 13: HTTPS only, certificate signed by the internal CA"
PLAIN_URL="http://${BASE#https://}"
CODE=$(command curl -s -o /dev/null -w "%{http_code}" --max-time 5 "$PLAIN_URL/version")
check "plain HTTP is not served" "000" "$CODE"
expect_fail "a client that does not trust the internal CA refuses the connection" \
    command curl -sf --max-time 5 "$BASE/version"
expect_ok "a client that trusts the internal CA accepts the certificate" \
    curl -sf "$BASE/version"

# ------------------------------------------------------------------------------
section "Test 14: internal endpoints are not reachable from the outside"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/internal/verify-token" -H "$H" -d "{\"token\":\"$ASH_TOKEN\"}")
check "POST /internal/verify-token through the broker returns 404" "404" "$CODE"
CODE=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/version")
check "POST /version returns 405" "405" "$CODE"
CODE=$(curl -s -o /dev/null -w "%{http_code}" "$BASE/does/not/exist")
check "unknown path returns 404" "404" "$CODE"

# ------------------------------------------------------------------------------
section "Test 15: Python 'requests' client"
if python3 -c "import requests" 2>/dev/null; then
    if OUT=$(python3 tests/requests-client.py "$BASE" "$CA_CERT" "$MISTY" "staryu_water_pwd_456" 2>&1); then
        pass "requests client: $OUT"
    else
        fail "requests client: $OUT"
    fi
else
    skip "python3 'requests' module not installed on this machine"
fi

# ------------------------------------------------------------------------------
section "Test 16: sign-up rate limiting (bursts of POST /signup)"
LAST=""
for i in $(seq 1 35); do
    LAST=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/signup" -H "$H" -d "{\"username\":\"$ASH\",\"password\":\"x\"}")
    [ "$LAST" = "429" ] && break
done
check "a burst of sign-ups ends with 429" "429" "$LAST"
date +%s > "${TMPDIR:-/tmp}/pokeapi-signup-burst"

summary "API tests"
