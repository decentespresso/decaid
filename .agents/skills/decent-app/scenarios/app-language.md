# Scenario: app language

Checks the `language` field of `/api/v1/settings` and that the native app follows it.

## Preconditions

```bash
scripts/sb-dev.sh start --connect-machine MockDe1
BASE=http://localhost:8080
ORIGINAL=$(curl -sf "$BASE/api/v1/settings" | jq -r .language)
```

A fresh install reports `system`.

## Supported values

```bash
for language in de zh-Hans zh-Hant en; do
  curl -sf -X POST "$BASE/api/v1/settings" \
    -H 'content-type: application/json' -d "{\"language\": \"$language\"}"
  curl -sf "$BASE/api/v1/settings" | jq -r .language
done
```

Each iteration prints the value that was just set, and the native pages change language without a restart.

## Validation

```bash
for payload in '{"language": "fr"}' '{"language": 5}'; do
  curl -s -w ' %{http_code}\n' -X POST "$BASE/api/v1/settings" \
    -H 'content-type: application/json' -d "$payload"
done
```

Both print `400` and list the valid values. The stored language stays unchanged.

## Teardown

```bash
curl -sf -X POST "$BASE/api/v1/settings" \
  -H 'content-type: application/json' -d "{\"language\": \"$ORIGINAL\"}"
scripts/sb-dev.sh stop
```
